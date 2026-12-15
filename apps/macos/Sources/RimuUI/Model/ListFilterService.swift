import Foundation
import RimuCore

/// Conversation lists under quick filters, as the app asks the core for
/// them (part of `MailService`). Every call blocks on the store; call them
/// off the main thread.
///
/// In each call a conversation is listed when, for every filter that is
/// on, one of its messages in the list matches. The `keepThreads`
/// conversations are listed whether they match or not, while they are in
/// the list's mailboxes: the ones the user opened under these filters, so
/// reading a message does not take its row away.
public protocol ListFilterService: AnyObject, Sendable {
    /// One window of a mailbox's conversations under quick filters, newest first.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - filter: The filters.
    ///   - keepThreads: Thread ids listed whether they match or not.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window; fewer than `limit` at the end.
    /// - Throws: `RimuError` when the store fails.
    func mailboxConversationsFiltered(
        mailboxId: Int64, filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow]

    /// One window of the conversations of several mailboxes together under quick filters.
    ///
    /// - Parameters:
    ///   - mailboxIds: The mailboxes.
    ///   - filter: The filters.
    ///   - keepThreads: Thread ids listed whether they match or not.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window; fewer than `limit` at the end.
    /// - Throws: `RimuError` when the store fails.
    func mailboxesConversationsFiltered(
        mailboxIds: [Int64], filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow]

    /// One window of a smart mailbox's conversations under quick filters.
    ///
    /// - Parameters:
    ///   - kind: The smart mailbox.
    ///   - filter: The filters.
    ///   - keepThreads: Thread ids listed whether they match or not.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window; fewer than `limit` at the end.
    /// - Throws: `RimuError` when the store fails.
    func smartConversationsFiltered(
        kind: SmartMailbox, filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow]
}
