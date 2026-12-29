import Foundation

/// Markdown for the lines of a rich text list, such as Writing Tools make of
/// a list they rewrite. Such a line starts with a tab, its bullet or number
/// and another tab, which Markdown reads as code.
public struct TextListMarkers {
    /// How wide the marker of the last line at each level is, the outermost first.
    private var widths: [Int] = []

    /// Start before the first line of a list.
    public init() {}

    /// What to write in place of the start of the list's next line.
    ///
    /// - Parameters:
    ///   - line: The line.
    ///   - levels: The lists the line is in, the outermost first: whether each is numbered.
    /// - Returns: The start to replace (UTF-16 units) and the Markdown for it,
    ///   indented under the lines the list is in, or `nil` for a line without
    ///   a marker between tabs.
    public mutating func next(_ line: String, levels: [Bool]) -> (length: Int, markdown: String)? {
        guard let isNumbered = levels.last, let start = line.prefixMatch(of: #/\t+([^\t\n]+)\t/#) else {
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
