import Foundation

/// What the filter chips do to the search text (spec items 3 to 6), as
/// pure edits in UTF-16 offsets like the field editor's.
public enum FilterChipEdits {
    /// Delete a token and one space next to it (the following one, or the
    /// preceding one at the end of the text). A token right before another
    /// (`from:"anna"budget`) leaves the space before it, which keeps the
    /// words around it apart.
    ///
    /// - Parameters:
    ///   - token: The token's UTF-16 range.
    ///   - text: The search text.
    /// - Returns: The new text, with the caret where the token was.
    public static func removing(_ token: Range<Int>, from text: String) -> SearchEdit {
        let units: [UInt16] = Array(text.utf16)
        var start: Int = min(token.lowerBound, units.count)
        var end: Int = min(token.upperBound, units.count)
        if end < units.count, units[end] == 0x20 {
            end += 1
        } else if end == units.count, start > 0, units[start - 1] == 0x20 {
            start -= 1
        }
        let result: [UInt16] = Array(units[..<start]) + Array(units[end...])
        return SearchEdit(text: String(decoding: result, as: UTF16.self), caret: start)
    }

    /// Append an operator (or a whole filter) to the text, after one space.
    ///
    /// - Parameters:
    ///   - insertion: "in:", "has:attachment", …
    ///   - text: The search text.
    /// - Returns: The new text, with the caret at its end.
    public static func appending(_ insertion: String, to text: String) -> SearchEdit {
        let needsSpace: Bool = !(text.isEmpty || text.hasSuffix(" "))
        let result: String = text + (needsSpace ? " " : "") + insertion
        return SearchEdit(text: result, caret: result.utf16.count)
    }

    /// Replace a token with other text.
    ///
    /// - Parameters:
    ///   - token: The token's UTF-16 range.
    ///   - replacement: The new text.
    ///   - text: The search text.
    /// - Returns: The new text, with the caret after the replacement.
    public static func replacing(_ token: Range<Int>, with replacement: String, in text: String) -> SearchEdit {
        let units: [UInt16] = Array(text.utf16)
        let start: Int = min(token.lowerBound, units.count)
        let end: Int = min(token.upperBound, units.count)
        let result: [UInt16] = Array(units[..<start]) + Array(replacement.utf16) + Array(units[end...])
        return SearchEdit(text: String(decoding: result, as: UTF16.self), caret: start + replacement.utf16.count)
    }

    /// What clicking a query chip's body selects in the field: the value for
    /// an operator with a value list, else the whole token.
    ///
    /// - Parameter chip: The chip.
    /// - Returns: The UTF-16 range, or `nil` for chips that do not select
    ///   (corrections and grey chips edit the text instead).
    public static func selection(for chip: FilterChip) -> Range<Int>? {
        switch chip.kind {
        case .query(let op, let token, let value):
            return op.opensValueList ? value : token
        case .correction, .suggestion:
            return nil
        }
    }
}
