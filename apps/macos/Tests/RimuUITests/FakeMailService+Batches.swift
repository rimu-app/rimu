import Foundation
import RimuCore
import RimuUI

/// The batches of the in-memory `MailService`.
final class FakeBatchStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The next batch id: far from the action ids, so a mix-up is noticed.
    private var nextID: Int64 = 9_000
    /// The single actions of each batch that can be undone.
    private var actions: [Int64: [Int64]] = [:]
    /// Batches the server has already heard of.
    private var sent: Set<Int64> = []
    /// The error the calls throw, if set.
    private var failure: Error?
    /// The batches passed to `undoBatch`, in order.
    private var undone: [Int64] = []

    /// The deletions asked for, in order.
    private var deleted: [(plan: DeletionPlanInfo, undoSeconds: UInt32)] = []
    /// Messages whose last move the server has not confirmed.
    private var held: Set<UInt64> = []
    /// Whether any plan was made on the main thread.
    private var plannedOnMain: Bool = false

    /// The deletions asked for, in order.
    var deletions: [(plan: DeletionPlanInfo, undoSeconds: UInt32)] {
        lock.withLock { deleted }
    }

    /// Messages whose last move the server has not confirmed: plans leave them out.
    var unconfirmed: Set<UInt64> {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    /// Whether any plan was made on the main thread.
    var hasPlannedOnMainThread: Bool {
        lock.withLock { plannedOnMain }
    }

    /// Note a deletion.
    ///
    /// - Parameters:
    ///   - plan: The plan passed.
    ///   - undoSeconds: The undo window passed.
    func recordDeletion(_ plan: DeletionPlanInfo, undoSeconds: UInt32) {
        lock.withLock { deleted.append((plan, undoSeconds)) }
    }

    /// Note where a plan was made.
    ///
    /// - Parameter onMainThread: Whether it was on the main thread.
    func countPlan(onMainThread: Bool) {
        lock.withLock { plannedOnMain = plannedOnMain || onMainThread }
    }

    /// The batches passed to `undoBatch`, in order.
    var undoCalls: [Int64] {
        lock.withLock { undone }
    }

    /// Make every later call throw (or stop doing so).
    ///
    /// - Parameter error: The error, or `nil`.
    func fail(with error: Error?) {
        lock.withLock { failure = error }
    }

    /// Make every batch so far one that cannot be taken back any more.
    func markSent() {
        lock.withLock { sent.formUnion(actions.keys) }
    }

    /// Throw the scripted failure, if any.
    func check() throws {
        if let failure = lock.withLock({ failure }) {
            throw failure
        }
    }

    /// Store a batch.
    ///
    /// - Parameters:
    ///   - ids: Its single actions.
    ///   - skipped: Messages left out.
    /// - Returns: The batch; without an id when it has no actions.
    func add(_ ids: [Int64], skipped: UInt32 = 0) -> BatchInfo {
        lock.withLock {
            guard !ids.isEmpty else {
                return BatchInfo(id: nil, messages: 0, skipped: skipped)
            }
            nextID += 1
            actions[nextID] = ids
            return BatchInfo(id: nextID, messages: UInt32(ids.count), skipped: skipped)
        }
    }

    /// Take a batch out to undo it.
    ///
    /// - Parameter id: The batch.
    /// - Returns: Its actions (none when it is unknown) and whether it was sent.
    func take(_ id: Int64) -> (ids: [Int64], isSent: Bool) {
        lock.withLock {
            undone.append(id)
            return (actions.removeValue(forKey: id) ?? [], sent.contains(id))
        }
    }
}

extension FakeMailService {
    /// See `BatchService.markMailboxesRead(mailboxIds:)`.
    ///
    /// - Returns: The batch.
    func markMailboxesRead(mailboxIds: [Int64]) throws -> BatchInfo {
        try batches.check()
        let unread: [(Int64, UInt64)] = mailboxIds.flatMap { mailbox in ids(in: mailbox).map { (mailbox, $0) } }
        return batches.add(try unread.compactMap { try setRead(mailboxId: $0.0, messageId: $0.1, read: true) })
    }

    /// See `BatchService.markSmartMailboxRead(kind:)`.
    ///
    /// - Returns: The batch.
    func markSmartMailboxRead(kind: SmartMailbox) throws -> BatchInfo {
        try batches.check()
        let rows: [MessageRow] = try smartMessages(kind: kind, offset: 0, limit: .max)
        return batches.add(
            try rows.compactMap { try setRead(mailboxId: $0.mailboxId ?? 0, messageId: $0.id, read: true) })
    }

    /// See `BatchService.undoBatch(batchId:)`.
    ///
    /// - Returns: How many came back, and for how many it was too late.
    func undoBatch(batchId: Int64) throws -> BatchUndoResult {
        try batches.check()
        let (ids, isSent) = batches.take(batchId)
        guard !isSent else {
            return BatchUndoResult(undone: 0, tooLate: UInt32(ids.count))
        }
        let undone: Int = try ids.reversed().filter { try undo(actionId: $0) }.count
        return BatchUndoResult(undone: UInt32(undone), tooLate: UInt32(ids.count - undone))
    }
}
