import Foundation

/// The smallest single replacement that turns one text into another: the
/// range of the old text that differs and what goes there. A formatting
/// action is given to the text view as one such edit, so it is one step to undo.
public struct TextReplacement: Equatable, Sendable {
    /// The UTF-16 range of the old text to replace.
    public let range: NSRange
    /// The text that replaces it.
    public let replacement: String

    /// Create a replacement.
    ///
    /// - Parameters:
    ///   - range: The UTF-16 range of the old text.
    ///   - replacement: The text that goes there.
    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    /// The replacement that turns `old` into `new`: everything between their
    /// common start and common end. It never cuts a surrogate pair in half.
    ///
    /// - Parameters:
    ///   - old: The text before.
    ///   - new: The text after.
    /// - Returns: The replacement, or `nil` when the texts are equal.
    public static func between(_ old: String, _ new: String) -> TextReplacement? {
        let before: [UInt16] = Array(old.utf16)
        let after: [UInt16] = Array(new.utf16)
        guard before != after else {
            return nil
        }
        let shorter: Int = min(before.count, after.count)
        var prefix: Int = 0
        while prefix < shorter && before[prefix] == after[prefix] {
            prefix += 1
        }
        if prefix > 0 && isHighSurrogate(before[prefix - 1]) {
            prefix -= 1
        }
        var suffix: Int = 0
        while suffix < shorter - prefix && before[before.count - 1 - suffix] == after[after.count - 1 - suffix] {
            suffix += 1
        }
        if suffix > 0 && isLowSurrogate(before[before.count - suffix]) {
            suffix -= 1
        }
        let replaced: NSRange = NSRange(location: prefix, length: before.count - prefix - suffix)
        let inserted: NSRange = NSRange(location: prefix, length: after.count - prefix - suffix)
        return TextReplacement(range: replaced, replacement: (new as NSString).substring(with: inserted))
    }

    /// Whether a UTF-16 unit is the first half of a surrogate pair.
    ///
    /// - Parameter unit: The unit.
    /// - Returns: True for 0xD800...0xDBFF.
    private static func isHighSurrogate(_ unit: UInt16) -> Bool {
        (0xD800...0xDBFF).contains(unit)
    }

    /// Whether a UTF-16 unit is the second half of a surrogate pair.
    ///
    /// - Parameter unit: The unit.
    /// - Returns: True for 0xDC00...0xDFFF.
    private static func isLowSurrogate(_ unit: UInt16) -> Bool {
        (0xDC00...0xDFFF).contains(unit)
    }
}
