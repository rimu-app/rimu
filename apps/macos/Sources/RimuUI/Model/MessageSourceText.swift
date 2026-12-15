import Foundation

/// One header of a message: its name and its unfolded, decoded value.
public struct SourceHeader: Equatable, Sendable {
    /// The header's name as written, such as "Received".
    public let name: String
    /// The header's value with folding undone and encoded words decoded.
    public let value: String

    /// Make a header.
    ///
    /// - Parameters:
    ///   - name: The header's name.
    ///   - value: The header's unfolded, decoded value.
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// The words and file names of the message source view (headers and raw message), kept apart from the views.
public enum MessageSourceText {
    /// Bytes of a raw message shown at most.
    public static let rawLimit: Int = 1_048_576

    /// The headers as text for Copy: one "Name: value" line per header, in order, with no trailing newline.
    ///
    /// - Parameter headers: The headers to copy.
    /// - Returns: The lines joined by "\n"; an empty string for no headers.
    public static func headersText(_ headers: [SourceHeader]) -> String {
        let lines: [String] = headers.map { (header: SourceHeader) -> String in
            "\(header.name): \(header.value)"
        }
        return lines.joined(separator: "\n")
    }

    /// The caption beside the switch on the Headers view.
    ///
    /// - Parameter count: How many headers the message has.
    /// - Returns: "No headers", "1 header" or "12 headers, in the order they arrived".
    public static func headersCaption(count: Int) -> String {
        if count < 1 {
            return "No headers"
        }
        if count == 1 {
            return "1 header"
        }
        return "\(count) headers, in the order they arrived"
    }

    /// The caption on the Raw Message view.
    ///
    /// - Parameter size: The message's size, already formatted, such as "186 KB".
    /// - Returns: "The message as it was delivered · 186 KB".
    public static func rawCaption(size: String) -> String {
        "The message as it was delivered · \(size)"
    }

    /// The line above a raw message that is cut.
    ///
    /// - Parameters:
    ///   - shown: The size shown, already formatted.
    ///   - total: The size of the whole message, already formatted.
    /// - Returns: "Showing the first 1 MB of 14 MB. Save the message to see all of it."
    public static func cutNotice(shown: String, total: String) -> String {
        "Showing the first \(shown) of \(total). Save the message to see all of it."
    }

    /// The file name a saved message is offered under.
    ///
    /// The subject loses `/`, `:`, `\` and control characters (each becomes a space), runs of white space become one
    /// space, leading dots go so the file is not hidden, and the name is cut to 120 characters.
    ///
    /// - Parameter subject: The message's subject.
    /// - Returns: The safe name plus ".eml"; "Untitled.eml" when nothing is left.
    public static func fileName(subject: String) -> String {
        let maxLength: Int = 120
        var collapsed: String = ""
        var pendingSpace: Bool = false
        for character: Character in subject {
            if isSeparatorLike(character) {
                pendingSpace = true
                continue
            }
            if pendingSpace && !collapsed.isEmpty {
                collapsed.append(" ")
            }
            pendingSpace = false
            collapsed.append(character)
        }
        var base: Substring = collapsed[...]
        while let first: Character = base.first, first == "." || first.isWhitespace {
            base = base.dropFirst()
        }
        base = trimmedEnd(base)
        if base.count > maxLength {
            base = trimmedEnd(base.prefix(maxLength))
        }
        if base.isEmpty {
            return "Untitled.eml"
        }
        return "\(base).eml"
    }

    /// Whether a character is replaced by a space in a file name: white space, `/`, `:`, `\` or a control character.
    ///
    /// - Parameter character: The character to look at.
    /// - Returns: `true` when it counts as a space.
    private static func isSeparatorLike(_ character: Character) -> Bool {
        if character.isWhitespace || character == "/" || character == ":" || character == "\\" {
            return true
        }
        return character.unicodeScalars.contains { (scalar: Unicode.Scalar) -> Bool in
            scalar.properties.generalCategory == .control
        }
    }

    /// Drop white space from the end.
    ///
    /// - Parameter text: The text to trim.
    /// - Returns: The text without trailing white space.
    private static func trimmedEnd(_ text: Substring) -> Substring {
        var result: Substring = text
        while let last: Character = result.last, last.isWhitespace {
            result = result.dropLast()
        }
        return result
    }
}

/// A raw message made ready to show.
public struct RawMessageText: Equatable, Sendable {
    /// The text shown: at most the first `limit` bytes decoded as UTF-8 (invalid bytes become U+FFFD), with line ends
    /// normalised to "\n" (CRLF and lone CR).
    public let text: String
    /// Bytes shown.
    public let shownBytes: Int
    /// Bytes of the whole message.
    public let totalBytes: Int

    /// Whether only the start of the message is shown.
    public var isCut: Bool { shownBytes < totalBytes }

    /// Make the text of a raw message.
    ///
    /// A cut that falls inside a multi-byte UTF-8 sequence backs up to the start of that sequence.
    ///
    /// - Parameters:
    ///   - data: The raw message.
    ///   - limit: The most bytes to show.
    public init(data: Data, limit: Int = MessageSourceText.rawLimit) {
        let total: Int = data.count
        var taken: Int = max(0, min(limit, total))
        if taken < total {
            taken = Self.backedUp(data, cut: taken)
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(taken)
        var index: Int = data.startIndex
        let end: Int = data.startIndex + taken
        while index < end {
            let byte: UInt8 = data[index]
            if byte == 13 {
                bytes.append(10)
                if index + 1 < end && data[index + 1] == 10 {
                    index += 1
                }
            } else {
                bytes.append(byte)
            }
            index += 1
        }
        self.text = String(decoding: bytes, as: UTF8.self)
        self.shownBytes = taken
        self.totalBytes = total
    }

    /// Move a cut back to the start of the multi-byte sequence it falls inside, if it does.
    ///
    /// - Parameters:
    ///   - data: The raw message.
    ///   - cut: How many bytes would be taken (less than the data's length).
    /// - Returns: The cut to use: `cut`, or up to 3 bytes less.
    private static func backedUp(_ data: Data, cut: Int) -> Int {
        let base: Int = data.startIndex
        var back: Int = 1
        while back <= 3 && cut - back >= 0 {
            let byte: UInt8 = data[base + cut - back]
            if byte & 0xC0 == 0x80 {
                back += 1
                continue
            }
            let length: Int
            if byte & 0xE0 == 0xC0 {
                length = 2
            } else if byte & 0xF0 == 0xE0 {
                length = 3
            } else if byte & 0xF8 == 0xF0 {
                length = 4
            } else {
                return cut
            }
            return length > back ? cut - back : cut
        }
        return cut
    }

    /// UTF-16 ranges of `text` to draw dimmed.
    ///
    /// These are header names with their colon (at the top and in each part) and MIME boundary lines. The message
    /// starts in a header block that ends at its first empty line; boundaries named by `boundary=` there are looked
    /// for in the body, and an opening boundary line starts the next part's header block.
    ///
    /// - Returns: The ranges in ascending order, none overlapping.
    public func dimmedRanges() -> [NSRange] {
        let units: [UInt16] = Array(text.utf16)
        let count: Int = units.count
        var ranges: [NSRange] = []
        var boundaries: Set<[UInt16]> = []
        var inHeaders: Bool = true
        var lineStart: Int = 0
        while lineStart < count {
            var lineEnd: Int = lineStart
            while lineEnd < count && units[lineEnd] != Self.newline {
                lineEnd += 1
            }
            if inHeaders {
                if lineEnd == lineStart {
                    inHeaders = false
                } else {
                    let first: UInt16 = units[lineStart]
                    if first != Self.space && first != Self.tab,
                        let colon: Int = Self.headerColon(units, from: lineStart, to: lineEnd)
                    {
                        ranges.append(NSRange(location: lineStart, length: colon - lineStart + 1))
                    }
                    Self.collectBoundaries(units, from: lineStart, to: lineEnd, into: &boundaries)
                }
            } else if !boundaries.isEmpty && lineEnd - lineStart >= 3
                && units[lineStart] == Self.dash && units[lineStart + 1] == Self.dash
            {
                switch Self.boundaryKind(units, from: lineStart, to: lineEnd, known: boundaries) {
                case .opening:
                    ranges.append(NSRange(location: lineStart, length: lineEnd - lineStart))
                    inHeaders = true
                case .closing:
                    ranges.append(NSRange(location: lineStart, length: lineEnd - lineStart))
                case .none:
                    break
                }
            }
            lineStart = lineEnd + 1
        }
        return ranges
    }

    /// The UTF-16 unit of "\n".
    private static let newline: UInt16 = 10
    /// The UTF-16 unit of a space.
    private static let space: UInt16 = 32
    /// The UTF-16 unit of a tab.
    private static let tab: UInt16 = 9
    /// The UTF-16 unit of "-".
    private static let dash: UInt16 = 45
    /// The UTF-16 unit of ":".
    private static let colon: UInt16 = 58
    /// The UTF-16 unit of ";".
    private static let semicolon: UInt16 = 59
    /// The UTF-16 unit of a double quote.
    private static let quote: UInt16 = 34
    /// The UTF-16 units of "boundary=" in lower case.
    private static let boundaryKey: [UInt16] = Array("boundary=".utf16)

    /// What a body line is with respect to the known boundaries.
    private enum BoundaryKind {
        /// The line is `--boundary`: a part's headers follow.
        case opening
        /// The line is `--boundary--`: the multipart ends.
        case closing
        /// The line is neither.
        case none
    }

    /// Find the colon that ends a header name on a line.
    ///
    /// - Parameters:
    ///   - units: The text's UTF-16 units.
    ///   - from: The line's first index.
    ///   - to: The line's end index (exclusive).
    /// - Returns: The colon's index, or `nil` when the line has no colon or its name is empty or holds a space or tab.
    private static func headerColon(_ units: [UInt16], from: Int, to: Int) -> Int? {
        var index: Int = from
        while index < to {
            let unit: UInt16 = units[index]
            if unit == colon {
                return index > from ? index : nil
            }
            if unit == space || unit == tab {
                return nil
            }
            index += 1
        }
        return nil
    }

    /// Add the values of every `boundary=` on a header line to the known boundaries.
    ///
    /// - Parameters:
    ///   - units: The text's UTF-16 units.
    ///   - from: The line's first index.
    ///   - to: The line's end index (exclusive).
    ///   - boundaries: The set to add to.
    private static func collectBoundaries(
        _ units: [UInt16], from: Int, to: Int, into boundaries: inout Set<[UInt16]>
    ) {
        let keyLength: Int = boundaryKey.count
        var index: Int = from
        while index + keyLength <= to {
            let unit: UInt16 = units[index] | 0x20
            guard unit == boundaryKey[0] else {
                index += 1
                continue
            }
            var matches: Bool = true
            var offset: Int = 1
            while offset < keyLength {
                let candidate: UInt16 = units[index + offset]
                let lowered: UInt16 = (candidate >= 65 && candidate <= 90) ? candidate + 32 : candidate
                if lowered != boundaryKey[offset] {
                    matches = false
                    break
                }
                offset += 1
            }
            if !matches {
                index += 1
                continue
            }
            var valueStart: Int = index + keyLength
            var valueEnd: Int = valueStart
            if valueStart < to && units[valueStart] == quote {
                valueStart += 1
                valueEnd = valueStart
                while valueEnd < to && units[valueEnd] != quote {
                    valueEnd += 1
                }
            } else {
                while valueEnd < to && units[valueEnd] != semicolon && units[valueEnd] != space
                    && units[valueEnd] != tab
                {
                    valueEnd += 1
                }
            }
            if valueEnd > valueStart {
                boundaries.insert(Array(units[valueStart..<valueEnd]))
            }
            index = max(valueEnd, index + keyLength)
        }
    }

    /// Say whether a body line is a boundary line.
    ///
    /// - Parameters:
    ///   - units: The text's UTF-16 units.
    ///   - from: The line's first index (the line starts with "--").
    ///   - to: The line's end index (exclusive).
    ///   - known: The boundaries named in the headers so far.
    /// - Returns: `.opening`, `.closing` or `.none`; trailing spaces and tabs are ignored.
    private static func boundaryKind(
        _ units: [UInt16], from: Int, to: Int, known: Set<[UInt16]>
    ) -> BoundaryKind {
        var end: Int = to
        while end > from + 2 && (units[end - 1] == space || units[end - 1] == tab) {
            end -= 1
        }
        let content: [UInt16] = Array(units[(from + 2)..<end])
        if known.contains(content) {
            return .opening
        }
        if content.count >= 2 && content[content.count - 1] == dash && content[content.count - 2] == dash
            && known.contains(Array(content[0..<(content.count - 2)]))
        {
            return .closing
        }
        return .none
    }
}
