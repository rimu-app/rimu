import AppKit
import CoreGraphics
import ImageIO
import XCTest

@testable import RimuUI

/// The place a photo was taken stays out of a draft; the picture and its
/// other details stay as they are.
final class PhotoLocationTests: XCTestCase {
    /// The image types photos come in.
    private static let types: [String] = [
        "public.jpeg", "public.heic", "public.png", "public.tiff", "public.avif",
    ]

    /// A small photo.
    ///
    /// - Parameters:
    ///   - type: The file type.
    ///   - located: Whether it says where it was taken.
    /// - Returns: The file's bytes.
    /// - Throws: When the Mac cannot write the type.
    private static func photo(_ type: String, located: Bool) throws -> Data {
        let context: CGContext = try XCTUnwrap(
            CGContext(
                data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 5, y: 5, width: 30, height: 30))
        var properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera 5"],
        ]
        if located {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 22.28, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 114.15, kCGImagePropertyGPSLongitudeRef: "E",
            ]
        }
        let data: NSMutableData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil), type)
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination), type)
        return data as Data
    }

    /// An image's details.
    ///
    /// - Parameter data: The file.
    /// - Returns: The properties of its first picture.
    private static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// An image's pixels.
    ///
    /// - Parameter data: The file.
    /// - Returns: The decoded bytes.
    private static func pixels(_ data: Data) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)?.dataProvider?.data) as Data
    }

    func testThePlaceGoesAndEverythingElseStays() throws {
        for type in Self.types {
            let photo: Data = try Self.photo(type, located: true)
            XCTAssertTrue(PhotoLocation.isPresent(in: photo), type)
            let cleaned: Data = PhotoLocation.removed(from: photo)
            XCTAssertFalse(PhotoLocation.isPresent(in: cleaned), type)
            var expected: [CFString: Any] = try Self.properties(photo)
            XCTAssertNotNil(expected.removeValue(forKey: kCGImagePropertyGPSDictionary), type)
            XCTAssertNotNil(expected[kCGImagePropertyExifDictionary], type)
            XCTAssertNotNil(expected[kCGImagePropertyOrientation], type)
            XCTAssertEqual(try Self.properties(cleaned) as NSDictionary, expected as NSDictionary, type)
            XCTAssertEqual(try Self.pixels(cleaned), try Self.pixels(photo), type)
            XCTAssertEqual(cleaned.count, photo.count, type)
        }
    }

    func testAFileWithoutAPlaceIsLeftAsItIs() throws {
        for type in Self.types {
            let photo: Data = try Self.photo(type, located: false)
            XCTAssertEqual(PhotoLocation.removed(from: photo), photo, type)
        }
        let text: Data = Data("II*\0 not a photo".utf8)
        XCTAssertEqual(PhotoLocation.removed(from: text), text)
    }

    func testThePlaceInXMPGoesToo() throws {
        let packet: String = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
            <rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" \
            xmp:CreatorTool="Darkroom" exif:GPSLatitude="22,16.8N"><exif:GPSLongitude>114,9.0E</exif:GPSLongitude>\
            </rdf:Description></rdf:RDF></x:xmpmeta>
            """
        let body: Data = Data("http://ns.adobe.com/xap/1.0/\0\(packet)".utf8)
        let length: Int = body.count + 2
        var photo: Data = try Self.photo("public.jpeg", located: true)
        photo.insert(contentsOf: [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + body, at: 2)
        let cleaned: Data = PhotoLocation.removed(from: photo)
        let written: String = try XCTUnwrap(String(data: cleaned, encoding: .isoLatin1))
        XCTAssertTrue(written.contains("xmp:CreatorTool=\"Darkroom\""))
        XCTAssertFalse(written.contains("GPSL"))
        XCTAssertFalse(written.contains("114,9.0E"))
        XCTAssertFalse(PhotoLocation.isPresent(in: cleaned))
    }

    func testACutOffFileIsNotReadPastItsEnd() throws {
        let photo: Data = try Self.photo("public.tiff", located: true)
        for length in stride(from: 0, to: photo.count, by: 97) {
            XCTAssertLessThanOrEqual(PhotoLocation.removed(from: photo.prefix(length)).count, length)
        }
    }

    func testAPhotoIsAttachedWithoutItsPlace() throws {
        let folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url: URL = folder.appendingPathComponent("IMG_1.jpg")
        let photo: Data = try Self.photo("public.jpeg", located: true)
        try photo.write(to: url)
        let file: IncomingFile = try IncomingFile.read(url)
        XCTAssertFalse(PhotoLocation.isPresent(in: file.data))
        XCTAssertEqual(try Data(contentsOf: url), photo, "the user's own file is not touched")
    }

    @MainActor
    func testAPhotoIsPastedWithoutItsPlace() throws {
        let board: NSPasteboard = NSPasteboard(name: NSPasteboard.Name("rimu-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(try Self.photo("public.png", located: true), forType: .png)
        let pasted: IncomingFile = try XCTUnwrap(MarkdownEditor.MarkdownTextView.image(from: board))
        XCTAssertFalse(PhotoLocation.isPresent(in: pasted.data))
    }
}
