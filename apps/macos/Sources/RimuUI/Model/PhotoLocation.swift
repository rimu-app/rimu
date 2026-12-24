import Foundation
import ImageIO

/// Takes the place a photo was taken out of its file, so that a photo in a
/// draft does not tell its reader where it was made.
///
/// The position is removed from the camera's details (the GPS directory of
/// EXIF, in JPEG, HEIC, AVIF, WebP, PNG, TIFF and raw files built on TIFF)
/// and from XMP. The file is edited in place: it keeps its length, its
/// picture bit for bit, and every other detail, such as the date and the
/// way the image is turned. ImageIO is only asked whether there is a
/// position: its own way to leave one out drops all EXIF of a JPEG and
/// changes nothing in the other types.
enum PhotoLocation {
    /// The EXIF tag that points to the GPS directory.
    private static let gpsPointerTag: Int = 0x8825
    /// The most directories followed in one EXIF block.
    private static let maxDirectories: Int = 16
    /// The bytes of each EXIF value type, by its number.
    private static let valueSizes: [Int] = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4]

    /// Whether an image file says where it was taken. Only headers are read.
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: `true` when a picture in it has a position; `false` for
    ///   anything that is not an image the Mac can read.
    static func isPresent(in data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return (0..<CGImageSourceGetCount(source)).contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let position = properties?[kCGImagePropertyGPSDictionary] as? [CFString: Any]
            return position.map { !$0.isEmpty } ?? false
        }
    }

    /// An image file without the place it was taken (blocking for large files).
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: The same bytes for a file without a position; else a copy
    ///   of the same length without it.
    static func removed(from data: Data) -> Data {
        guard isPresent(in: data) else {
            return data
        }
        var bytes: [UInt8] = [UInt8](data)
        removeFromEXIF(&bytes)
        removeFromXMP(&bytes)
        sealPNG(&bytes)
        return Data(bytes)
    }

    // MARK: EXIF

    /// Remove the GPS directory of every EXIF block (a file can hold several
    /// pictures, each with its own). A block is found by the header all of
    /// them start with, wherever the file type keeps it.
    ///
    /// - Parameter bytes: The file.
    private static func removeFromEXIF(_ bytes: inout [UInt8]) {
        var at: Int = 0
        while at + 8 <= bytes.count {
            if bytes[at] == 0x49, bytes[at + 1] == 0x49, bytes[at + 2] == 0x2A, bytes[at + 3] == 0 {
                removeFromBlock(&bytes, block: EXIFBlock(start: at, littleEndian: true))
            } else if bytes[at] == 0x4D, bytes[at + 1] == 0x4D, bytes[at + 2] == 0, bytes[at + 3] == 0x2A {
                removeFromBlock(&bytes, block: EXIFBlock(start: at, littleEndian: false))
            }
            at += 1
        }
    }

    /// One EXIF block: where its offsets count from and its byte order.
    private struct EXIFBlock {
        /// Where the block starts in the file.
        let start: Int
        /// Whether numbers have their low byte first.
        let littleEndian: Bool

        /// Read a number.
        ///
        /// - Parameters:
        ///   - bytes: The file.
        ///   - offset: Where it is, from the block's start.
        ///   - size: Its length, 2 or 4 bytes.
        /// - Returns: The number, or `nil` past the end of the file.
        func number(_ bytes: [UInt8], at offset: Int, size: Int) -> Int? {
            let first: Int = start + offset
            guard offset >= 0, first + size <= bytes.count else {
                return nil
            }
            let read: ArraySlice<UInt8> = bytes[first..<first + size]
            return (littleEndian ? Array(read.reversed()) : Array(read)).reduce(0) { $0 << 8 | Int($1) }
        }
    }

    /// Remove the GPS directory of one EXIF block with the entries that
    /// point to it. Anything that does not read as EXIF is left alone.
    ///
    /// - Parameters:
    ///   - bytes: The file.
    ///   - block: The block.
    private static func removeFromBlock(_ bytes: inout [UInt8], block: EXIFBlock) {
        var next: Int? = block.number(bytes, at: 4, size: 4)
        var visited: Set<Int> = []
        while let directory = next, directory >= 8, visited.count < maxDirectories, visited.insert(directory).inserted,
            var count = block.number(bytes, at: directory, size: 2), count > 0,
            block.start + directory + 2 + count * 12 + 4 <= bytes.count
        {
            var index: Int = 0
            while index < count {
                let entry: Int = directory + 2 + index * 12
                guard block.number(bytes, at: entry, size: 2) == gpsPointerTag,
                    let position = block.number(bytes, at: entry + 8, size: 4),
                    erasePosition(&bytes, block: block, directory: position)
                else {
                    index += 1
                    continue
                }
                // The entries after it and the link to the next directory move up into its place.
                let end: Int = directory + 2 + count * 12 + 4
                let moved: [UInt8] = Array(bytes[(block.start + entry + 12)..<(block.start + end)])
                bytes.replaceSubrange(
                    (block.start + entry)..<(block.start + end), with: moved + [UInt8](repeating: 0, count: 12))
                count -= 1
                bytes[block.start + directory] = UInt8(block.littleEndian ? count & 0xFF : count >> 8)
                bytes[block.start + directory + 1] = UInt8(block.littleEndian ? count >> 8 : count & 0xFF)
            }
            next = block.number(bytes, at: directory + 2 + count * 12, size: 4)
        }
    }

    /// Overwrite a GPS directory and the values it points to with zeros.
    ///
    /// - Parameters:
    ///   - bytes: The file.
    ///   - block: The EXIF block it belongs to.
    ///   - directory: Where it is, from the block's start.
    /// - Returns: `false`, with nothing changed, when no GPS directory is
    ///   there (its tags are 0 to 31).
    private static func erasePosition(_ bytes: inout [UInt8], block: EXIFBlock, directory: Int) -> Bool {
        guard directory >= 8, let count = block.number(bytes, at: directory, size: 2), count <= 64,
            block.start + directory + 2 + count * 12 <= bytes.count
        else {
            return false
        }
        var erased: [Range<Int>] = [directory..<(directory + 2 + count * 12)]
        for index in 0..<count {
            let entry: Int = directory + 2 + index * 12
            guard let tag = block.number(bytes, at: entry, size: 2), tag <= 31,
                let type = block.number(bytes, at: entry + 2, size: 2), valueSizes.indices.contains(type),
                let values = block.number(bytes, at: entry + 4, size: 4),
                let offset = block.number(bytes, at: entry + 8, size: 4)
            else {
                return false
            }
            let length: Int = values * valueSizes[type]
            if length > 4 {
                guard offset >= 8, block.start + offset + length <= bytes.count else {
                    return false
                }
                erased.append(offset..<(offset + length))
            }
        }
        for range in erased {
            for offset in range {
                bytes[block.start + offset] = 0
            }
        }
        return true
    }

    // MARK: XMP

    /// Overwrite the `exif:GPS…` properties of every XMP packet with spaces,
    /// written as attributes or as elements.
    ///
    /// - Parameter bytes: The file.
    private static func removeFromXMP(_ bytes: inout [UInt8]) {
        let data: Data = Data(bytes)
        var from: Int = 0
        while let start = data.range(of: Data("<x:xmpmeta".utf8), in: from..<data.count),
            let end = data.range(of: Data("</x:xmpmeta>".utf8), in: start.upperBound..<data.count)
        {
            // Latin-1 keeps one character for each byte, so places in the text are places in the file.
            let text: NSString = (String(data: data[start.lowerBound..<end.upperBound], encoding: .isoLatin1) ?? "") as NSString
            for match in xmpPosition.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
                for offset in match.range.location..<(match.range.location + match.range.length) {
                    bytes[start.lowerBound + offset] = 0x20
                }
            }
            from = end.upperBound
        }
    }

    /// A position property of XMP: an attribute, an element with its content, or an empty element.
    private static let xmpPosition: NSRegularExpression = {
        let pattern: String =
            #"exif:GPS\w+\s*=\s*("[^"]*"|'[^']*')|<exif:(GPS\w+)(\s[^>]*)?(?<!/)>.*?</exif:\2\s*>|<exif:GPS\w+[^>]*/>"#
        // The pattern is fixed and valid.
        return try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    }()

    // MARK: PNG

    /// Write the checksums of a PNG's detail chunks (`eXIf`, `iTXt`) again.
    /// Any other file is left alone.
    ///
    /// - Parameter bytes: The file.
    private static func sealPNG(_ bytes: inout [UInt8]) {
        guard bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else {
            return
        }
        let png: EXIFBlock = EXIFBlock(start: 0, littleEndian: false)
        var chunk: Int = 8
        while let length = png.number(bytes, at: chunk, size: 4), chunk + 12 + length <= bytes.count {
            let end: Int = chunk + 8 + length
            let name: String = String(decoding: bytes[(chunk + 4)..<(chunk + 8)], as: UTF8.self)
            if name == "eXIf" || name == "iTXt" {
                let sum: UInt32 = checksum(bytes[(chunk + 4)..<end])
                for index in 0..<4 {
                    bytes[end + index] = UInt8(truncatingIfNeeded: sum >> UInt32(24 - 8 * index))
                }
            }
            chunk = end + 4
        }
    }

    /// The CRC-32 a PNG chunk ends with.
    ///
    /// - Parameter bytes: The chunk's name and content.
    /// - Returns: The checksum.
    private static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var sum: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            sum ^= UInt32(byte)
            for _ in 0..<8 {
                sum = sum & 1 == 1 ? (sum >> 1) ^ 0xEDB8_8320 : sum >> 1
            }
        }
        return ~sum
    }
}
