import Foundation

/// What Esc does in the "Filter senders" field.
enum SenderFilterEscape: Equatable {
    /// Clear the typed text (the field keeps the keyboard).
    case clearText
    /// Nothing is typed: give up the keyboard.
    case leaveField
}

/// The rules of Settings › Remote content › "ALWAYS LOAD FOR" (Figma
/// 236:31912, 236:32029, 236:32104, 121:9449): senders A to Z by the whole
/// address ignoring case, the "Filter senders" field shown above 8 senders or
/// while it has text, and a case-insensitive substring filter. Pure.
enum SenderFilter {
    /// The field shows when there are more senders than this.
    static let fieldThreshold: Int = 8

    /// One row of a list of senders.
    struct Row: Identifiable {
        /// The sender's address.
        let address: String
        /// Whether no row follows.
        let isLast: Bool

        /// Tells the row from others by the address's bytes (`SenderAddresses.identity(of:)`).
        var id: String {
            SenderAddresses.identity(of: address)
        }
    }

    /// The rows of a list.
    ///
    /// - Parameter addresses: The senders, in the order shown.
    /// - Returns: A row for each.
    static func rows(_ addresses: [String]) -> [Row] {
        addresses.enumerated().map { Row(address: $1, isLast: $0 == addresses.count - 1) }
    }

    /// The senders A to Z by the whole address, ignoring case.
    ///
    /// - Parameter addresses: The senders, in any order.
    /// - Returns: The same senders sorted; addresses equal but for case keep
    ///   a fixed order (plain comparison) so the list never shuffles.
    static func sorted(_ addresses: [String]) -> [String] {
        addresses.sorted { left, right in
            let a: String = left.lowercased()
            let b: String = right.lowercased()
            return a == b ? left < right : a < b
        }
    }

    /// The senders whose address contains the typed text anywhere, ignoring
    /// case, A to Z.
    ///
    /// - Parameters:
    ///   - addresses: The senders, in any order.
    ///   - query: The typed text, as typed; empty keeps every sender.
    /// - Returns: The matching senders, sorted as `sorted(_:)`.
    static func matches(_ addresses: [String], query: String) -> [String] {
        let all: [String] = sorted(addresses)
        guard !query.isEmpty else {
            return all
        }
        let needle: String = query.lowercased()
        return all.filter { $0.lowercased().contains(needle) }
    }

    /// Whether the "Filter senders" field shows.
    ///
    /// - Parameters:
    ///   - senderCount: How many senders there are, filter aside.
    ///   - query: The typed text.
    /// - Returns: `true` above `fieldThreshold` senders, or while text is typed
    ///   (so it stays until cleared when removals drop the list to 8 or fewer).
    static func showsField(senderCount: Int, query: String) -> Bool {
        senderCount > fieldThreshold || !query.isEmpty
    }

    /// What Esc does in the field.
    ///
    /// - Parameter query: The typed text.
    /// - Returns: `.clearText` while text is typed, else `.leaveField`.
    static func escape(query: String) -> SenderFilterEscape {
        query.isEmpty ? .leaveField : .clearText
    }
}
