import Foundation
import RimuCore
import RimuUI

/// Deleting for good in the in-memory `MailService`. A copy's UID is its
/// message id, and every message has 1,000 bytes.
extension FakeMailService {
    /// See `BatchService.planEmptyMailboxes(mailboxIds:)`.
    ///
    /// - Returns: The plan.
    func planEmptyMailboxes(mailboxIds: [Int64]) throws -> DeletionPlanInfo {
        try plan(mailboxIds.map { ($0, ids(in: $0)) })
    }

    /// See `BatchService.planEmptySmartMailbox(kind:)`.
    ///
    /// - Returns: The plan.
    func planEmptySmartMailbox(kind: SmartMailbox) throws -> DeletionPlanInfo {
        guard kind == .trash || kind == .spam else {
            throw RimuError.Invalid(message: "not Trash or Spam")
        }
        let wanted: MailboxKind = kind == .trash ? .trash : .junk
        let mailboxes: [Int64] = try accounts().flatMap { try self.mailboxes(accountId: $0.id) }
            .filter { $0.kind == wanted }.map(\.id)
        return try planEmptyMailboxes(mailboxIds: mailboxes)
    }

    /// See `BatchService.planDeleteMessages(messages:)`.
    ///
    /// - Returns: The plan.
    func planDeleteMessages(messages: [ListedMessage]) throws -> DeletionPlanInfo {
        try plan(messages.map { listed in (listed.mailboxId, ids(in: listed.mailboxId).filter { $0 == listed.messageId }) })
    }

    /// See `BatchService.planDeleteConversations(conversations:)`.
    ///
    /// - Returns: The plan.
    func planDeleteConversations(conversations: [ListedConversation]) throws -> DeletionPlanInfo {
        try plan(
            conversations.map { listed in
                (listed.mailboxId, ids(in: listed.mailboxId).filter { message($0)?.threadId == listed.threadId })
            })
    }

    /// See `BatchService.deleteForGood(plan:undoSeconds:)`.
    ///
    /// - Returns: The batch; copies no longer there are skipped.
    func deleteForGood(plan: DeletionPlanInfo, undoSeconds: UInt32) throws -> BatchInfo {
        try batches.check()
        batches.recordDeletion(plan, undoSeconds: undoSeconds)
        var actions: [Int64] = []
        var skipped: UInt32 = 0
        for part in plan.parts {
            for uid in part.uids {
                if ids(in: part.mailboxId).contains(UInt64(uid)) {
                    actions.append(try trash(mailboxId: part.mailboxId, messageId: UInt64(uid)))
                } else {
                    skipped += 1
                }
            }
        }
        return batches.add(actions, skipped: skipped)
    }

    /// Put a plan together, leaving out what the server has not confirmed (`FakeBatchStore.unconfirmed`).
    ///
    /// - Parameter copies: Mailboxes with message ids.
    /// - Returns: The plan.
    /// - Throws: The scripted failure.
    private func plan(_ copies: [(Int64, [UInt64])]) throws -> DeletionPlanInfo {
        callHold.passThrough()
        try refuseRead("plan")
        try batches.check()
        batches.countPlan(onMainThread: Thread.isMainThread)
        let held: Set<UInt64> = batches.unconfirmed
        let parts: [DeletionPartInfo] = copies.compactMap { mailbox, ids in
            let uids: [UInt32] = ids.filter { !held.contains($0) }.map { UInt32($0) }
            return uids.isEmpty ? nil : DeletionPartInfo(mailboxId: mailbox, uidvalidity: 1, uids: uids)
        }
        let count: Int = parts.reduce(0) { $0 + $1.uids.count }
        return DeletionPlanInfo(
            messages: UInt32(count), bytes: UInt64(count) * 1_000,
            skipped: UInt32(copies.flatMap(\.1).filter(held.contains).count), parts: parts)
    }
}
