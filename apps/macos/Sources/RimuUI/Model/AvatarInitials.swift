import Foundation

/// The letters on an initials avatar.
public enum AvatarInitials {
    /// The letters of the coloured avatar: the first letters of the first and
    /// last words of the display name ("Anna Petrova" and "Anna Maria Petrova"
    /// give "AP", "GitHub" gives "G", "Ольга Иванова" gives "ОИ"); without a
    /// name (or when the name is an address), the first letter of the address.
    /// Words without a letter or digit (an emoji, a dash) are skipped.
    ///
    /// - Parameters:
    ///   - name: The sender's display name, if any.
    ///   - email: The sender's address, if any.
    /// - Returns: One or two uppercased letters, or "?" when there are none.
    public static func of(name: String?, email: String?) -> String {
        let trimmed: String = (name ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespacesAndNewlines))
        if !trimmed.isEmpty, !trimmed.contains("@") {
            let letters: [Character] = trimmed.split(whereSeparator: \.isWhitespace).compactMap(firstLetter(of:))
            if let first = letters.first, let last = letters.last {
                return (letters.count > 1 ? String([first, last]) : String(first)).uppercased()
            }
        }
        let address: String = email ?? (trimmed.contains("@") ? trimmed : "")
        if let letter = firstLetter(of: Substring(address)) {
            return String(letter).uppercased()
        }
        return "?"
    }

    /// The letters of the plain (inset) avatar used while sender avatars are
    /// off: up to two initials of the shown name, splitting on spaces, dots
    /// and "@" ("Anna Petrova" gives "AP", "anna.p@x.org" gives "AP"); quotes
    /// and other punctuation are not initials ("'Amazon Web Services' via
    /// AWS" gives "AW"), and words without a letter or digit are skipped. This is
    /// the reading pane's rule from before sender avatars, kept so that look
    /// does not change.
    ///
    /// - Parameter name: The sender's name or address as shown.
    /// - Returns: The initials, uppercased, or "?".
    public static func plain(of name: String) -> String {
        let words: [Substring] = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" })
        let letters: [Character] = Array(words.compactMap(firstLetter(of:)).prefix(2))
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    /// The first letter or digit of a word.
    ///
    /// - Parameter word: The word.
    /// - Returns: The character, or `nil` when the word has none.
    private static func firstLetter(of word: Substring) -> Character? {
        word.first { $0.isLetter || $0.isNumber }
    }
}
