import Foundation

/// Cleaning of the account form's one-line fields: pasted line breaks never
/// reach a value, and values are trimmed when they are used.
public enum FormText {
    /// The characters removed from one-line values: carriage return, line feed, tab.
    static let breaks: Set<Character> = ["\r", "\n", "\r\n", "\t"]

    /// A value as one line: CR, LF and tab characters removed anywhere (a
    /// pasted multi-line value becomes one line). Other spaces are kept.
    ///
    /// - Parameter text: The value as typed or pasted.
    /// - Returns: The value without line breaks and tabs.
    public static func oneLine(_ text: String) -> String {
        String(text.filter { !breaks.contains($0) })
    }

    /// A password as it is set: one line, and trimmed at both ends when the
    /// change brought several characters at once (a paste); a space typed
    /// key by key is kept, so inner spaces survive.
    ///
    /// - Parameters:
    ///   - text: The new value.
    ///   - previous: The value before the change.
    /// - Returns: The cleaned value.
    public static func password(_ text: String, previous: String) -> String {
        let line: String = oneLine(text)
        guard line.count - previous.count > 1 else {
            return line
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// A port as it is set: digits only.
    ///
    /// - Parameter text: The value as typed or pasted.
    /// - Returns: The digits.
    public static func digits(_ text: String) -> String {
        String(text.filter(\.isASCII).filter(\.isNumber))
    }

    /// A value as it is used (signing in, adding the account, saving the
    /// secret): one line and trimmed at both ends.
    ///
    /// - Parameter text: The value.
    /// - Returns: The cleaned value.
    public static func used(_ text: String) -> String {
        oneLine(text).trimmingCharacters(in: .whitespaces)
    }

    /// The number of letters in a Google app password.
    static let appPasswordLength: Int = 16

    /// Whether a secret looks like a Google app password: exactly 16 ASCII
    /// letters once all whitespace is removed (Google shows them in four
    /// groups of four).
    ///
    /// - Parameter text: The secret as typed or pasted.
    /// - Returns: `true` when it has that shape.
    public static func looksLikeAppPassword(_ text: String) -> Bool {
        let letters: String = String(text.filter { !$0.isWhitespace })
        return letters.count == appPasswordLength && letters.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// A secret as it is sent to a Google host: an app password without its
    /// spaces ("abcd efgh ijkl mnop" and "abcdefghijklmnop" are the same
    /// one), anything else as `used` leaves it.
    ///
    /// - Parameter text: The secret as typed or pasted.
    /// - Returns: The 16 letters when the secret looks like an app password,
    ///   otherwise the secret as one line, trimmed at both ends.
    public static func appPassword(_ text: String) -> String {
        guard looksLikeAppPassword(text) else {
            return used(text)
        }
        return String(text.filter { !$0.isWhitespace })
    }
}
