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

    /// What emptying some mailboxes would delete, changing nothing.
    ///
    /// - Parameter mailboxIds: The mailboxes, Trash or Spam only.
    /// - Returns: The exact copies with their number and size.
    /// - Throws: `RimuError` when a mailbox is neither or the store fails.
    func planEmptyMailboxes(mailboxIds: [Int64]) throws -> DeletionPlanInfo

    /// What emptying a smart mailbox would delete, changing nothing.
    ///
    /// - Parameter kind: Trash or Spam.
    /// - Returns: As for `planEmptyMailboxes(mailboxIds:)`.
    /// - Throws: `RimuError` for any other kind or when the store fails.
    func planEmptySmartMailbox(kind: SmartMailbox) throws -> DeletionPlanInfo

    /// What deleting listed messages for good would delete; copies in other mailboxes stay.
    ///
    /// - Parameter messages: The messages, each with the Trash or Spam mailbox it is listed in.
    /// - Returns: As for `planEmptyMailboxes(mailboxIds:)`.
    /// - Throws: `RimuError` for any other mailbox or when the store fails.
    func planDeleteMessages(messages: [ListedMessage]) throws -> DeletionPlanInfo

    /// What deleting listed conversations for good would delete; their
    /// messages in other mailboxes stay.
    ///
    /// - Parameter conversations: The conversations, each with the Trash or Spam mailbox it is listed in.
    /// - Returns: As for `planEmptyMailboxes(mailboxIds:)`.
    /// - Throws: `RimuError` for any other mailbox or when the store fails.
    func planDeleteConversations(conversations: [ListedConversation]) throws -> DeletionPlanInfo

    /// Delete a plan's copies for good: at once here, on the server by the
    /// first delivery after the undo time.
    ///
    /// - Parameters:
    ///   - plan: The plan the user confirmed.
    ///   - undoSeconds: How long `undoBatch(batchId:)` can bring everything back.
    /// - Returns: The batch; copies that changed since the plan was made are `skipped`.
    /// - Throws: `RimuError` when the store fails; nothing is deleted then.
    func deleteForGood(plan: DeletionPlanInfo, undoSeconds: UInt32) throws -> BatchInfo

    /// Take a batch back: what was not sent is dropped, and read marks the
    /// server has are reversed; a deletion comes back until it is sent.
    ///
    /// - Parameter batchId: The batch, from one of the calls here (never the
    ///   id of a single action).
    /// - Returns: How many copies are back as they were, and for how many it was too late.
    /// - Throws: `RimuError` when the store fails.
    func undoBatch(batchId: Int64) throws -> BatchUndoResult
}
