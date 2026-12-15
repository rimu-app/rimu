import Foundation
import RimuCore

/// Filtered conversation lists: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.mailboxConversationsFiltered(mailboxId:filter:keepThreads:offset:limit:)`.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - filter: The filters.
    ///   - keepThreads: Thread ids listed whether they match or not.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window.
    public func mailboxConversationsFiltered(
        mailboxId: Int64, filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow] {
        try core.mailboxConversationsFiltered(
            mailboxId: mailboxId, filter: filter, keepThreads: keepThreads, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.mailboxesConversationsFiltered(mailboxIds:filter:keepThreads:offset:limit:)`.
    ///
    /// - Parameters:
    ///   - mailboxIds: The mailboxes.
    ///   - filter: The filters.
    ///   - keepThreads: Thread ids listed whether they match or not.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window.
    public func mailboxesConversationsFiltered(
        mailboxIds: [Int64], filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow] {
        try core.mailboxesConversationsFiltered(
            mailboxIds: mailboxIds, filter: filter, keepThreads: keepThreads, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.smartConversationsFiltered(kind:filter:keepThreads:offset:limit:)`.
    ///
    /// - Parameters:
    ///   - kind: The smart mailbox.
    ///   - filter: The filters.
    ///   - keepThreads: Thread ids listed whether they match or not.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window.
    public func smartConversationsFiltered(
        kind: SmartMailbox, filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow] {
        try core.smartConversationsFiltered(
            kind: kind, filter: filter, keepThreads: keepThreads, offset: offset, limit: limit)
    }
}
