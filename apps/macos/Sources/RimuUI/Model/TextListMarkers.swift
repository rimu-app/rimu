import Foundation

/// Markdown for the lines of a rich text list, such as Writing Tools make of
/// a list they rewrite. Such a line starts with a tab, its bullet or number
/// and another tab, which Markdown reads as code.
public struct TextListMarkers {
    /// How wide the marker of the last line at each level is, the outermost first.
    private var widths: [Int] = []
    /// How many of the outermost levels had no line yet, so that their width is a guess.
    private var guessed: Int = 0

    /// Start before the first line of a list.
    public init() {}

    /// Start inside a list that is Markdown already.
    ///
    /// - Parameter earlier: The text before the list's next line. The next
    ///   line may be in the items still open at its end.
    public init(after earlier: String) {
        // Where the text of each open item starts, the outermost first.
        var starts: [Int] = []
        var isAfterBlank: Bool = true
        for line in Self.lastBlock(of: earlier) {
            if Self.isBlank(line) {
                isAfterBlank = true
                continue
            }
            let indent: Int = Self.indent(of: line)
            if let item = line.prefixMatch(of: Self.markdownItem), !Self.isDivider(line) {
                starts.removeAll { $0 > indent }
                starts.append(item.0.count)
            } else if isAfterBlank || Self.startsBlock(line) {
                starts.removeAll { $0 > indent }
            }
            // Any other line goes on with the paragraph before it, however it is indented.
            isAfterBlank = false
        }
        var outer: Int = 0
        for start in starts {
            widths.append(start - outer)
            outer = start
        }
    }

    /// The lines at the end of a text that can tell which items are open.
    ///
    /// - Parameter text: The text.
    /// - Returns: Its lines after the last one that is in no list for certain:
    ///   one at the margin that is no item and has a blank line before it.
    private static func lastBlock(of text: String) -> [Substring] {
        let lines: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false)
        let last: Int? = lines.indices.last { index in
            guard let first = lines[index].first, !first.isWhitespace, index == 0 || isBlank(lines[index - 1]) else {
                return false
            }
            return lines[index].prefixMatch(of: markdownItem) == nil
        }
        return Array(lines[(last ?? 0)...])
    }

    /// How far a line is indented.
    ///
    /// - Parameter line: The line.
    /// - Returns: The columns before its text, with tab stops every four.
    private static func indent(of line: Substring) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $1 == "\t" ? ($0 / 4 + 1) * 4 : $0 + 1 }
    }

    /// Whether a line is a divider, such as `---` or `* * *`.
    ///
    /// - Parameter line: The line.
    /// - Returns: True when it is.
    private static func isDivider(_ line: Substring) -> Bool {
        line.wholeMatch(of: #/\s*(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})/#) != nil
    }

    /// Whether a line is a divider or starts a heading, a quote or a code
    /// block, which ends the paragraph before it.
    ///
    /// - Parameter line: The line.
    /// - Returns: True when it does.
    private static func startsBlock(_ line: Substring) -> Bool {
        isDivider(line) || line.prefixMatch(of: #/\s*(?:\#{1,6}\s|>|```|~~~)/#) != nil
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
        (line.prefixMatch(of: markdownItem) != nil && !isDivider(line[...])) || line.prefixMatch(of: richMarker) != nil
    }

    /// A bullet or a number between tabs, and not a word of an indented line.
    private static var richMarker: Regex<Substring> {
        #/\t+(?:[0-9A-Za-z]{1,9}[.)]|[^\w\s])\t/#
    }

    /// The start of a rich text list's line: tabs, the bullet or number, and a tab.
    private static var richItem: Regex<(Substring, Substring)> {
        #/\t+([^\t\n]+)\t/#
    }

    /// What to write in place of the start of the list's next line.
    ///
    /// - Parameters:
    ///   - line: The line. It may have a Markdown marker already, whose indent is worked out again.
    ///   - levels: The lists the line is in, the outermost first: whether each is numbered.
    /// - Returns: The start to replace (UTF-16 units), the Markdown for it,
    ///   indented under the lines the list is in, and whether one of those
    ///   lines is missing, so that the indent is a guess; `nil` for a line
    ///   without a marker.
    public mutating func next(_ line: String, levels: [Bool]) -> (length: Int, markdown: String, isGuess: Bool)? {
        guard let isNumbered = levels.last,
            let start = line.prefixMatch(of: Self.richItem) ?? line.prefixMatch(of: Self.markdownItem)
        else {
            return nil
        }
        // A level not seen yet is as wide as its shortest marker.
        for level in levels.indices.dropLast() where level >= widths.count {
            widths.append(levels[level] ? 3 : 2)
            guessed = widths.count
        }
        let number: Int = Int(start.0.filter { $0.isASCII && $0.isNumber }) ?? 1
        let marker: String = isNumbered ? "\(number). " : "- "
        let depth: Int = levels.count - 1
        let indent: Int = widths.prefix(depth).reduce(0, +)
        widths = widths.prefix(depth) + [marker.count]
        guessed = min(guessed, depth)
        return (start.0.utf16.count, String(repeating: " ", count: indent) + marker, guessed > 0 && depth > 0)
    }
}
