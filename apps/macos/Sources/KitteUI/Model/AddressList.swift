import Foundation

/// Parses and lightly validates the comma-separated address fields of compose.
///
/// Accepts `anna@example.com` and `Anna Petrova <anna@example.com>`, separated
/// by commas, semicolons or newlines. Validation is deliberately light: one
/// `@`, a non-empty local part, and a dotted domain without spaces; the server
/// has the final word.
public enum AddressList {
    /// The result of parsing one field.
    public struct Parsed: Equatable, Sendable {
        /// The valid addresses, bare (`anna@example.com`), in order.
        public let addresses: [String]
        /// The entries that are not addresses, as typed.
        public let invalid: [String]
    }

    /// Parse a field.
    ///
    /// - Parameters:
    ///   - text: The field text.
    ///   - includeTrailing: Whether to judge the last entry even when no
    ///     separator follows it (true when sending; false while typing, so the
    ///     entry being typed is not flagged yet).
    /// - Returns: Valid addresses and invalid entries.
    public static func parse(_ text: String, includeTrailing: Bool = true) -> Parsed {
        let separators: CharacterSet = CharacterSet(charactersIn: ",;\n")
        var entries: [String] = text.components(separatedBy: separators)
        let endsWithSeparator: Bool = text.unicodeScalars.last.map(separators.contains) ?? false
        if !includeTrailing && !endsWithSeparator && !entries.isEmpty {
            entries.removeLast()
        }
        var addresses: [String] = []
        var invalid: [String] = []
        for entry in entries {
            let trimmed: String = entry.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                continue
            }
            if let address = address(in: trimmed) {
                addresses.append(address)
            } else {
                invalid.append(trimmed)
            }
        }
        return Parsed(addresses: addresses, invalid: invalid)
    }

    /// Extract and check the address of one entry.
    ///
    /// - Parameter entry: A trimmed entry, bare or `Name <address>`.
    /// - Returns: The bare address, or `nil` when it is not valid.
    static func address(in entry: String) -> String? {
        var candidate: String = entry
        if let open = entry.lastIndex(of: "<") {
            guard entry.hasSuffix(">") else {
                return nil
            }
            candidate = String(entry[entry.index(after: open)..<entry.index(before: entry.endIndex)])
                .trimmingCharacters(in: .whitespaces)
        }
        return isValid(candidate) ? candidate : nil
    }

    /// Light syntax check of a bare address.
    ///
    /// - Parameter address: The address.
    /// - Returns: `true` when it looks like `local@domain.tld`.
    static func isValid(_ address: String) -> Bool {
        let parts: [Substring] = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
            !address.contains("<"), !address.contains(">")
        else {
            return false
        }
        let domain: Substring = parts[1]
        let labels: [Substring] = domain.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
    }
}
