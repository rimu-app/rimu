import RimuCore

extension BulkAction {
    /// What the action changes for a listed row. Moving to a chosen folder
    /// and the labels take the whole conversation everywhere, as their
    /// picker says ("Move 1 conversation to…"): the core has no call for one
    /// message. Every other action keeps to what the row stands for.
    ///
    /// - Parameter listed: What the row stands for where the command was given.
    /// - Returns: The scope the action is carried out with.
    func scope(for listed: RowScope) -> RowScope {
        switch self {
        case .archive, .trash, .spam, .notSpam, .markRead, .markUnread, .star, .unstar:
            return listed
        case .move, .addLabel, .removeLabel:
            return .conversation
        }
    }

    /// Queue the action for one row, off the main thread.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - mailbox: The mailbox it is listed in.
    ///   - scope: Whether its conversation or the one message changes (`scope(for:)`).
    ///   - destination: The mailbox to move to, or the label.
    ///   - service: The mail core.
    /// - Returns: The ids of the queued actions, for undo; empty when nothing changed.
    /// - Throws: The core's error.
    func queue(
        on row: MessageRow, in mailbox: Int64, scope: RowScope, destination: Int64?, service: MailService
    ) throws -> [Int64] {
        let threadID: Int64 = row.threadId
        let messageID: UInt64 = row.id
        switch self {
        case .archive:
            switch scope {
            case .message:
                return [try service.archive(mailboxId: mailbox, messageId: messageID)]
            case .conversation:
                return try service.archiveThread(mailboxId: mailbox, threadId: threadID)
            }
        case .trash:
            switch scope {
            case .message:
                return [try service.trash(mailboxId: mailbox, messageId: messageID)]
            case .conversation:
                return try service.trashThread(mailboxId: mailbox, threadId: threadID)
            }
        case .spam:
            switch scope {
            case .message:
                return [try service.spam(mailboxId: mailbox, messageId: messageID)]
            case .conversation:
                return try service.spamThread(mailboxId: mailbox, threadId: threadID)
            }
        case .notSpam:
            switch scope {
            case .message:
                return [try service.notSpam(mailboxId: mailbox, messageId: messageID)]
            case .conversation:
                return try service.notSpamThread(mailboxId: mailbox, threadId: threadID)
            }
        case .markRead, .markUnread:
            let read: Bool = self == .markRead
            switch scope {
            case .message:
                return try service.setRead(mailboxId: mailbox, messageId: messageID, read: read).map { [$0] } ?? []
            case .conversation:
                return try service.setThreadRead(mailboxId: mailbox, threadId: threadID, read: read)
            }
        case .star, .unstar:
            // A conversation's star is its newest message's: the row's own.
            return try service.setStarred(mailboxId: mailbox, messageId: messageID, starred: self == .star).map { [$0] } ?? []
        case .move:
            guard let destination else {
                return []
            }
            return try service.moveThreadTo(mailboxId: mailbox, threadId: threadID, destinationId: destination)
        case .addLabel:
            guard let destination else {
                return []
            }
            return try service.addThreadLabel(mailboxId: mailbox, threadId: threadID, labelId: destination)
        case .removeLabel:
            guard let destination else {
                return []
            }
            return try service.removeThreadLabel(threadId: threadID, labelId: destination)
        }
    }
}
