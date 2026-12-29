import Foundation
import RimuCore

/// Markdown for the lines of a rich text list, such as Writing Tools make of
/// a list they rewrite. Such a line starts with a tab, its bullet or number
/// and another tab, which Markdown reads as code.
public struct TextListMarkers {
    /// The column where the text of the last line at each level starts, the outermost first.
    private var textColumns: [Int]

    /// Start before the first line of a list.
    public init() {
        textColumns = []
    }

    /// Start inside a list that is Markdown already.
    ///
    /// - Parameter items: The items that the next line may be in (`openListItems`).
    public init(in items: [OpenListItem]) {
        textColumns = items.map { Int($0.textColumn) }
    }

    /// Whether a line is a divider, such as `---` or `* * *`.
    ///
    /// - Parameter line: The line.
    /// - Returns: True when it is.
    private static func isDivider(_ line: Substring) -> Bool {
        line.wholeMatch(of: #/\s*(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})/#) != nil
    }

    /// A Markdown list item up to its text: the indent, the marker and the space after it.
    private static var markdownItem: Regex<Substring> {
        #/[ \t]*(?:[-*+]|[0-9]{1,9}[.)])(?:[ \t]+|(?=\n)|$)/#
    }

    /// Whether a line shows nothing.
    ///
    /// - Parameter line: The line.
    /// - Returns: True for an empty one and for one of spaces and tabs.
    public static func isBlank(_ line: some StringProtocol) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    /// Whether a line is an item of a list, in Markdown or as a rich text list has it.
    ///
    /// - Parameter line: The line.
    /// - Returns: True when it starts with a marker.
    public static func isItem(_ line: String) -> Bool {
        (line.prefixMatch(of: markdownItem) != nil && !isDivider(line[...])) || line.prefixMatch(of: richMarker) != nil
    }

    /// A bullet or a number between tabs, and not a word of an indented line.
    private static var richMarker: Regex<Substring> {
        #/\t+(?:[0-9A-Za-z]{1,9}[.)]|[^\w\s])\t/#
    }

    /// The start of a rich text list's line: tabs, the bullet or number, and a tab.
    private static var richItem: Regex<Substring> {
        #/\t+[^\t\n]+\t/#
    }

    /// What to write in place of the start of the list's next line.
    ///
    /// - Parameters:
    ///   - line: The line. It may have a Markdown marker already, whose indent is worked out again.
    ///   - levels: The lists the line is in, the outermost first: whether each is numbered.
    /// - Returns: The start to replace (UTF-16 units), how far to indent it
    ///   under the lines the list is in and its marker, or `nil` for a line
    ///   without a marker.
    public mutating func next(_ line: String, levels: [Bool]) -> (length: Int, indent: Int, marker: String)? {
        guard let isNumbered = levels.last,
            let start = line.prefixMatch(of: Self.richItem)?.output ?? line.prefixMatch(of: Self.markdownItem)?.output
        else {
            return nil
        }
        // A level not seen yet is as wide as its shortest marker. Four
        // columns past the last item there is, the line would be code.
        let limit: Int = (textColumns.last ?? 0) + 3
        for level in levels.indices.dropLast() where level >= textColumns.count {
            textColumns.append(min((textColumns.last ?? 0) + (levels[level] ? 3 : 2), limit))
        }
        let number: Int = Int(start.filter { $0.isASCII && $0.isNumber }) ?? 1
        let marker: String = isNumbered ? "\(number). " : "- "
        let depth: Int = levels.count - 1
        let indent: Int = depth == 0 ? 0 : textColumns[depth - 1]
        textColumns = textColumns.prefix(depth) + [indent + marker.count]
        return (start.utf16.count, indent, marker)
    }
}
