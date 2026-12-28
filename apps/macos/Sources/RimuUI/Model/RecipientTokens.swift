import Foundation

/// Splits an address field's text into finished entries (shown as chips) and
/// the entry being typed, and edits it. Pure functions over the field text,
/// which stays the single source of truth (`ComposeDraft.to` and friends).
public enum RecipientTokens {
    /// Characters that end an entry.
    static let separators: CharacterSet = CharacterSet(charactersIn: ",;\n")

    /// The finished entries: those followed by a separator, trimmed, non-empty.
    ///
    /// - Parameter text: The field text.
    /// - Returns: The entries in order.
    public static func committed(_ text: String) -> [String] {
        var parts: [String] = text.components(separatedBy: separators)
        parts.removeLast()
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The entry being typed: the text after the last separator, without leading spaces.
    ///
    /// - Parameter text: The field text.
    /// - Returns: The token under the cursor (the field edits at the end).
    public static func trailing(_ text: String) -> String {
        let last: String = text.components(separatedBy: separators).last ?? ""
        return String(last.drop(while: { $0 == " " || $0 == "\t" }))
    }

    /// The field text with the token being typed replaced.
    ///
    /// - Parameters:
    ///   - text: The field text.
    ///   - token: The new token.
    /// - Returns: Finished entries joined by ", ", then the token.
    public static func replacingTrailing(in text: String, with token: String) -> String {
        let entries: [String] = committed(text)
        return entries.isEmpty ? token : entries.joined(separator: ", ") + ", " + token
    }

    /// Accept an address for the token being typed: it becomes a finished entry,
    /// followed by ", " so typing continues with the next one.
    ///
    /// - Parameters:
    ///   - address: The plain address to insert.
    ///   - text: The field text.
    /// - Returns: The new field text.
    public static func accepting(_ address: String, in text: String) -> String {
        (committed(text) + [address]).joined(separator: ", ") + ", "
    }

    /// Remove one finished entry, keeping the token being typed.
    ///
    /// - Parameters:
    ///   - index: The entry's position in `committed(_:)`.
    ///   - text: The field text.
    /// - Returns: The new field text.
    public static func removing(at index: Int, in text: String) -> String {
        var entries: [String] = committed(text)
        guard entries.indices.contains(index) else {
            return text
        }
        entries.remove(at: index)
        let token: String = trailing(text)
        return entries.isEmpty ? token : entries.joined(separator: ", ") + ", " + token
    }

    /// Remove several finished entries, keeping the token being typed.
    ///
    /// - Parameters:
    ///   - indexes: The entries' positions in `committed(_:)`.
    ///   - text: The field text.
    /// - Returns: The new field text.
    static func removing(_ indexes: Set<Int>, in text: String) -> String {
        // From the last one, so the positions before it stay right.
        indexes.sorted(by: >).reduce(text) { removing(at: $1, in: $0) }
    }

    /// Add finished entries at the end, before the token being typed; an
    /// address that is typed in full becomes an entry first. An entry whose
    /// address is there already is not added again.
    ///
    /// - Parameters:
    ///   - entries: The entries to add.
    ///   - text: The field text.
    /// - Returns: The new field text.
    static func appending(_ entries: [String], to text: String) -> String {
        var token: String = trailing(text)
        var all: [String] = committed(text)
        let typed: String = token.trimmingCharacters(in: .whitespaces)
        if AddressList.address(in: typed) != nil {
            all.append(typed)
            token = ""
        }
        for entry in entries where position(of: entry, in: all) == nil {
            all.append(entry)
        }
        return all.map { $0 + ", " }.joined() + token
    }

    /// Where an entry's address is in a list of entries.
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - entries: The list.
    /// - Returns: The first entry that is the same mailbox
    ///   (`SenderAddresses.same`), whatever its name; for an entry without an
    ///   address, the first one with the same text, whatever its letter case.
    static func position(of entry: String, in entries: [String]) -> Int? {
        guard let address = AddressList.address(in: entry) else {
            let text: String = entry.lowercased()
            return entries.firstIndex { AddressList.address(in: $0) == nil && $0.lowercased() == text }
        }
        return entries.firstIndex { other in
            AddressList.address(in: other).map { SenderAddresses.same($0, address) } ?? false
        }
    }
}
