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
}
