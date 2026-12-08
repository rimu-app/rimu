import Foundation

/// How a stretch of Markdown source is drawn in the editor, beyond the body
/// text style. The styles combine (bold inside a heading, italic struck
/// through); the editor turns a combination into one font.
public struct MarkdownTextStyle: OptionSet, Hashable, Sendable {
    /// The raw bits.
    public let rawValue: UInt8

    /// Create a style from its bits.
    ///
    /// - Parameter rawValue: The bits.
    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// `**bold**`: semibold.
    public static let bold: MarkdownTextStyle = MarkdownTextStyle(rawValue: 1 << 0)
    /// `*italic*`: italic.
    public static let italic: MarkdownTextStyle = MarkdownTextStyle(rawValue: 1 << 1)
    /// `~~struck~~`: a line through the text.
    public static let strikethrough: MarkdownTextStyle = MarkdownTextStyle(rawValue: 1 << 2)
    /// Inline code and fenced code: the monospaced font.
    public static let code: MarkdownTextStyle = MarkdownTextStyle(rawValue: 1 << 3)
    /// A heading line: semibold and larger.
    public static let heading: MarkdownTextStyle = MarkdownTextStyle(rawValue: 1 << 4)
    /// A pipe-table line: the monospaced font, so the columns line up.
    public static let table: MarkdownTextStyle = MarkdownTextStyle(rawValue: 1 << 5)
}

/// One styled stretch of the source.
public struct MarkdownStyleRun: Equatable, Sendable {
    /// The UTF-16 range.
    public let range: NSRange
    /// The style of every character in the range.
    public let style: MarkdownTextStyle

    /// Create a run.
    ///
    /// - Parameters:
    ///   - range: The UTF-16 range.
    ///   - style: The style.
    public init(range: NSRange, style: MarkdownTextStyle) {
        self.range = range
        self.style = style
    }
}

/// What the editor needs to draw a draft as styled Markdown.
public struct MarkdownStyling: Equatable, Sendable {
    /// The marker characters, drawn in text/tertiary (see `MarkdownMarkers`).
    public let markers: [NSRange]
    /// The styled stretches: sorted, not overlapping, each with a non-empty
    /// style. Text outside them is body text.
    public let runs: [MarkdownStyleRun]
    /// The fence delimiter lines in order (backtick counts; negative for a
    /// closing line). The only construct whose effect reaches other lines:
    /// while this list is unchanged, an edit restyles only its own paragraphs.
    public let fenceDelimiters: [Int]
}

/// Finds how each part of a Markdown draft is drawn while it is written: bold
/// text semibold, italic text italic, struck text struck, code and tables in
/// the monospaced font, heading lines larger. Pure; the text itself is never
/// changed, and the markers stay in it.
public enum MarkdownStyles {
    /// Scan a draft.
    ///
    /// - Parameter text: The Markdown source.
    /// - Returns: The markers, the styled runs and the fence delimiters.
    public static func styling(of text: String) -> MarkdownStyling {
        let scanner: LineScanner = MarkdownMarkers.scanner(for: text)
        return MarkdownStyling(
            markers: scanner.ranges,
            runs: flatten(scanner.spans, length: scanner.units.count),
            fenceDelimiters: scanner.fenceDelimiters
        )
    }

    /// The styled runs of a draft.
    ///
    /// - Parameter text: The Markdown source.
    /// - Returns: The runs: sorted, not overlapping, body text left out.
    public static func runs(in text: String) -> [MarkdownStyleRun] {
        styling(of: text).runs
    }

    /// Turn nested spans into runs that do not overlap, joining the styles
    /// where spans cover the same characters.
    ///
    /// - Parameters:
    ///   - spans: The spans, in any order; they may nest.
    ///   - length: The text length in UTF-16 units.
    /// - Returns: The runs, sorted by position.
    static func flatten(_ spans: [MarkdownStyleRun], length: Int) -> [MarkdownStyleRun] {
        guard !spans.isEmpty else {
            return []
        }
        var bits: [UInt8] = Array(repeating: 0, count: length)
        for span in spans {
            let end: Int = min(span.range.location + span.range.length, length)
            var index: Int = max(span.range.location, 0)
            while index < end {
                bits[index] |= span.style.rawValue
                index += 1
            }
        }
        var runs: [MarkdownStyleRun] = []
        var start: Int = 0
        while start < length {
            let value: UInt8 = bits[start]
            var end: Int = start + 1
            while end < length && bits[end] == value {
                end += 1
            }
            if value != 0 {
                runs.append(
                    MarkdownStyleRun(
                        range: NSRange(location: start, length: end - start), style: MarkdownTextStyle(rawValue: value)))
            }
            start = end
        }
        return runs
    }

    /// The part of a draft to restyle after an edit: the edited paragraphs,
    /// or everything when the edit changed the fence delimiters (opening or
    /// closing a fenced block restyles the lines after it).
    ///
    /// - Parameters:
    ///   - text: The text after the edit.
    ///   - edited: The edited range in `text`, or `nil` when unknown.
    ///   - fencesChanged: Whether the fence delimiters differ from before the edit.
    /// - Returns: The UTF-16 range to restyle (whole paragraphs).
    public static func restyleRange(in text: String, edited: NSRange?, fencesChanged: Bool) -> NSRange {
        let source: NSString = text as NSString
        let whole: NSRange = NSRange(location: 0, length: source.length)
        guard let edited, !fencesChanged else {
            return whole
        }
        let location: Int = min(max(edited.location, 0), source.length)
        let length: Int = min(max(edited.length, 0), source.length - location)
        return source.paragraphRange(for: NSRange(location: location, length: length))
    }
}
