import RimuCore

/// The read marks and stars the user changed on search results since the
/// search last found them. A result can go missing because of that
/// (`is:unread`, `-is:starred`); with the flags from before, the core can say
/// whether it did (`MailService.searchAmong`).
struct SearchMarks {
    /// One flag of a message.
    private struct Change {
        /// What it was when the search found the message.
        let before: Bool
        /// What it was set to here.
        var now: Bool
    }

    /// The changed read marks, by message.
    private var read: [UInt64: Change] = [:]
    /// The changed stars, by message.
    private var starred: [UInt64: Change] = [:]

    /// Note that a flag was set. One that is as before again is not changed.
    ///
    /// - Parameters:
    ///   - changes: The changes of that flag.
    ///   - id: The message.
    ///   - shown: The flag its row showed.
    ///   - now: The flag now.
    private static func note(_ changes: inout [UInt64: Change], _ id: UInt64, from shown: Bool, to now: Bool) {
        var change: Change = changes[id] ?? Change(before: shown, now: shown)
        change.now = now
        changes[id] = change.before == now ? nil : change
    }

    /// Note that a row was marked.
    ///
    /// - Parameters:
    ///   - row: The row as it was shown.
    ///   - marked: The row as it is now.
    mutating func note(_ row: MessageRow, as marked: MessageRow) {
        Self.note(&read, row.id, from: row.isRead, to: marked.isRead)
        Self.note(&starred, row.id, from: row.isStarred, to: marked.isStarred)
    }

    /// The search found messages with the flags they have: what was changed before does not matter any more.
    ///
    /// - Parameter ids: The messages.
    mutating func forget(_ ids: some Sequence<UInt64>) {
        for id in ids {
            read[id] = nil
            starred[id] = nil
        }
    }

    /// The flags a message had before it was marked here.
    ///
    /// - Parameter id: The message.
    /// - Returns: Those that were changed; `nil` when none was.
    func before(_ id: UInt64) -> AssumedFlags? {
        guard read[id] != nil || starred[id] != nil else {
            return nil
        }
        return AssumedFlags(messageId: id, read: read[id]?.before, starred: starred[id]?.before)
    }

    /// Whether a message still has the flags it was given here.
    ///
    /// - Parameter current: The message as it is now.
    /// - Returns: `false` when one of them was changed elsewhere.
    func hold(for current: MessageRow) -> Bool {
        (read[current.id].map { $0.now == current.isRead } ?? true)
            && (starred[current.id].map { $0.now == current.isStarred } ?? true)
    }
}
