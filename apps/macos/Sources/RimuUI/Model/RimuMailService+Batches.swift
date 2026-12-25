import Foundation
import RimuCore

/// Actions on whole mailboxes: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.markMailboxesRead(mailboxIds:)`.
    ///
    /// - Parameter mailboxIds: The mailboxes.
    /// - Returns: The batch and how many messages it changed.
    public func markMailboxesRead(mailboxIds: [Int64]) throws -> BatchInfo {
        try core.markMailboxesRead(mailboxIds: mailboxIds)
    }

    /// Forwards to `Rimu.markSmartMailboxRead(kind:)`.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: The batch and how many messages it changed.
    public func markSmartMailboxRead(kind: SmartMailbox) throws -> BatchInfo {
        try core.markSmartMailboxRead(kind: kind)
    }

    /// Forwards to `Rimu.planEmptyMailboxes(mailboxIds:)`.
    ///
    /// - Parameter mailboxIds: The mailboxes.
    /// - Returns: The plan.
    public func planEmptyMailboxes(mailboxIds: [Int64]) throws -> DeletionPlanInfo {
        try core.planEmptyMailboxes(mailboxIds: mailboxIds)
    }

    /// Forwards to `Rimu.planEmptySmartMailbox(kind:)`.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: The plan.
    public func planEmptySmartMailbox(kind: SmartMailbox) throws -> DeletionPlanInfo {
        try core.planEmptySmartMailbox(kind: kind)
    }

    /// Forwards to `Rimu.planDeleteMessages(messages:)`.
    ///
    /// - Parameter messages: The messages with their mailboxes.
    /// - Returns: The plan.
    public func planDeleteMessages(messages: [ListedMessage]) throws -> DeletionPlanInfo {
        try core.planDeleteMessages(messages: messages)
    }

    /// Forwards to `Rimu.planDeleteConversations(conversations:)`.
    ///
    /// - Parameter conversations: The conversations with their mailboxes.
    /// - Returns: The plan.
    public func planDeleteConversations(conversations: [ListedConversation]) throws -> DeletionPlanInfo {
        try core.planDeleteConversations(conversations: conversations)
    }

    /// Forwards to `Rimu.deleteForGood(plan:undoSeconds:)`.
    ///
    /// - Parameters:
    ///   - plan: The confirmed plan.
    ///   - undoSeconds: The undo window.
    /// - Returns: The batch.
    public func deleteForGood(plan: DeletionPlanInfo, undoSeconds: UInt32) throws -> BatchInfo {
        try core.deleteForGood(plan: plan, undoSeconds: undoSeconds)
    }

    /// Forwards to `Rimu.undoBatch(batchId:)`.
    ///
    /// - Parameter batchId: The batch.
    /// - Returns: How many copies came back, and for how many it was too late.
    public func undoBatch(batchId: Int64) throws -> BatchUndoResult {
        try core.undoBatch(batchId: batchId)
    }
}
