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

    /// Forwards to `Rimu.undoBatch(batchId:)`.
    ///
    /// - Parameter batchId: The batch.
    /// - Returns: How many copies came back, and for how many it was too late.
    public func undoBatch(batchId: Int64) throws -> BatchUndoResult {
        try core.undoBatch(batchId: batchId)
    }
}
