import RimuCore

/// Where a search of the fake finds its hits (`FakeMailService.setSearchHits`),
/// by the rules of the core: a query that names no mailbox hides Trash and Spam.
struct FakeSearchScope: Equatable {
    /// Only messages in this mailbox (`in:inbox`, `label:x`); `nil` for every one that is not hidden.
    var mailbox: Int64?
    /// Whether mail in Trash and Spam is found too (`in:all`).
    var includesThrownAway: Bool = false
    /// Only unread messages (`is:unread`).
    var isUnread: Bool = false
    /// Only messages with a star (`is:starred`), or only those without (`-is:starred`); `nil` for all.
    var isStarred: Bool?

    /// A query of words only.
    static let plain: FakeSearchScope = FakeSearchScope()
    /// `in:all`.
    static let all: FakeSearchScope = FakeSearchScope(includesThrownAway: true)
    /// `is:unread`.
    static let unread: FakeSearchScope = FakeSearchScope(isUnread: true)

    /// Whether the search finds a message.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - mailboxes: The mailboxes that hold it.
    ///   - movedTo: Where a move that waits for the server puts it, if one does.
    /// - Returns: `false` when it is hidden or somewhere else.
    func finds(_ message: MessageRow, in mailboxes: [MailboxInfo], movedTo: MailboxKind?) -> Bool {
        if isUnread, message.isRead {
            return false
        }
        if let isStarred, message.isStarred != isStarred {
            return false
        }
        if let mailbox {
            return mailboxes.contains { $0.id == mailbox }
        }
        let kinds: [MailboxKind] = mailboxes.map(\.kind) + (movedTo.map { [$0] } ?? [])
        return includesThrownAway || !kinds.contains { $0 == .trash || $0 == .junk }
    }
}
