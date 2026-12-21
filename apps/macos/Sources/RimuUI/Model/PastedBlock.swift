import Foundation

/// Where a pasted block of Markdown (a table) goes in a draft: on a
/// paragraph of its own, since a pipe table is only a table there.
public enum PastedBlock {
    /// The text to put in place of the selection so that the block stands
    /// on a paragraph of its own.
    ///
    /// A blank line is added before the block and after it only where one
    /// is missing: none at the start of the text or after a blank line, and
    /// none at the end of the text or before a line break.
    ///
    /// - Parameters:
    ///   - block: The block's Markdown, ending with a line feed.
    ///   - text: The draft's text.
    ///   - selection: The selection the block replaces, in UTF-16 units.
    /// - Returns: The block with the line feeds it needs around it.
    public static func text(_ block: String, in text: String, selection: NSRange) -> String {
        let units: [UInt16] = Array(text.utf16)
        let start: Int = min(max(selection.location, 0), units.count)
        let end: Int = min(max(NSMaxRange(selection), start), units.count)
        let lineFeed: UInt16 = 0x0A
        var breaksBefore: Int = 0
        while breaksBefore < 2, start - breaksBefore > 0, units[start - breaksBefore - 1] == lineFeed {
            breaksBefore += 1
        }
        let before: String = start == 0 ? "" : String(repeating: "\n", count: 2 - breaksBefore)
        let after: String = end == units.count || units[end] == lineFeed ? "" : "\n"
        return before + block + after
    }
}
