import Foundation

/// Markdown for the lines of a rich text list, such as Writing Tools make of
/// a list they rewrite. Such a line starts with a tab, its bullet or number
/// and another tab, which Markdown reads as code.
public struct TextListMarkers {
    /// How wide the marker of the last line at each level is, the outermost first.
    private var widths: [Int] = []

    /// Start before the first line of a list.
    public init() {}

    /// Start inside a list that is Markdown already.
    ///
    /// - Parameter earlier: The text before the list's next line. The items at
    ///   its end, blank lines aside, are those the next line may be in.
    public init(after earlier: String) {
        // Where the text of each enclosing item starts, the innermost first.
        var starts: [Int] = []
        var indent: Int = .max
        for line in earlier.split(separator: "\n", omittingEmptySubsequences: true).reversed() where !Self.isBlank(line) {
            guard indent > 0, let item = line.prefixMatch(of: Self.markdownItem) else {
                break
            }
            if item.1.count < indent {
                indent = item.1.count
                starts.append(item.0.count)
            }
        }
        var outer: Int = 0
        for start in starts.reversed() {
            widths.append(start - outer)
            outer = start
        }
    }

    /// A Markdown list item up to its text: the indent, the marker and the spaces after it.
    private static var markdownItem: Regex<(Substring, Substring)> {
        #/( *)(?:[-*+]|[0-9]{1,9}[.)]) +/#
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
        line.prefixMatch(of: markdownItem) != nil || line.prefixMatch(of: richItem) != nil
    }

    /// The start of a rich text list's line: tabs, the bullet or number, and a tab.
    private static var richItem: Regex<(Substring, Substring)> {
        #/\t+([^\t\n]+)\t/#
    }

    /// What to write in place of the start of the list's next line.
    ///
    /// - Parameters:
    ///   - line: The line.
    ///   - levels: The lists the line is in, the outermost first: whether each is numbered.
    /// - Returns: The start to replace (UTF-16 units) and the Markdown for it,
    ///   indented under the lines the list is in, or `nil` for a line without
    ///   a marker between tabs.
    public mutating func next(_ line: String, levels: [Bool]) -> (length: Int, markdown: String)? {
        guard let isNumbered = levels.last, let start = line.prefixMatch(of: Self.richItem) else {
            return nil
        }
        // A level not seen yet is as wide as its shortest marker.
        for level in levels.indices.dropLast() where level >= widths.count {
            widths.append(levels[level] ? 3 : 2)
        }
        let number: Int = Int(start.1.filter { $0.isASCII && $0.isNumber }) ?? 1
        let marker: String = isNumbered ? "\(number). " : "- "
        let depth: Int = levels.count - 1
        let indent: Int = widths.prefix(depth).reduce(0, +)
        widths = widths.prefix(depth) + [marker.count]
        return (start.0.utf16.count, String(repeating: " ", count: indent) + marker)
    }
}
