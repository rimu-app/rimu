import Foundation
import RimuCore

/// Actions on a whole mailbox, which the core queues and undoes as one
/// batch (part of `MailService`). Every call blocks on the store; call them
/// off the main thread. The server is told by the next delivery after the
/// undo window.
public protocol BatchService: AnyObject, Sendable {
    /// Mark every unread message that some mailboxes list now as read.
    ///
    /// - Parameter mailboxIds: The mailboxes.
    /// - Returns: The batch for `undoBatch(batchId:)` (`nil` when nothing
    ///   was unread) and how many messages it changed.
    /// - Throws: `RimuError` when the store fails.
    func markMailboxesRead(mailboxIds: [Int64]) throws -> BatchInfo

    /// Mark every unread message that a smart mailbox lists now as read.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: As for `markMailboxesRead(mailboxIds:)`.
    /// - Throws: `RimuError` when the store fails.
    func markSmartMailboxRead(kind: SmartMailbox) throws -> BatchInfo

    /// Take a batch back: what was not sent is dropped, and read marks the
    /// server has are reversed.
    ///
    /// - Parameter batchId: The batch, from one of the calls here (never the
    ///   id of a single action).
    /// - Returns: How many copies are back as they were, and for how many it was too late.
    /// - Throws: `RimuError` when the store fails.
    func undoBatch(batchId: Int64) throws -> BatchUndoResult
}
