import Foundation
import Observation
import RimuCore

/// How one delivery pass ended.
public enum DeliveryOutcome: Equatable, Sendable {
    /// It ran, with the core's counts.
    case delivered(DeliverySummary)
    /// It failed: the group and the raw message.
    case failed(SyncFailure, message: String)
}

/// Sends queued mail and applies queued actions on the server without
/// waiting for a sync round (`deliver`), on short connections.
///
/// Passes are requested after a send (once its undo window has passed),
/// after archive / trash / flag / read actions (debounced per account),
/// on the sync tick for accounts mid-round, and at launch. One account
/// never runs two passes at once: a request while one runs queues a single
/// follow-up. An account without a saved secret is skipped silently; a
/// failed pass is simply retried at the next trigger. An account being
/// removed gets no timer and no pass, and what its running pass reports is
/// dropped (`beginRemoval`).
@MainActor
@Observable
public final class DeliveryCoordinator {
    /// Wait after a send with the default undo-send delay before delivering.
    public static let sendDelay: Duration = sendDelay(undoSeconds: GeneralSettings.defaultUndoSendSeconds)

    /// Wait after a send before delivering: its undo-send delay plus a
    /// margin, or nothing when undo send is off.
    ///
    /// - Parameter undoSeconds: The delay the message was queued with.
    /// - Returns: The wait.
    public static func sendDelay(undoSeconds: Int) -> Duration {
        undoSeconds > 0 ? .seconds(undoSeconds) + .milliseconds(500) : .zero
    }
    /// Wait after an action before delivering (after its undo window).
    public static let actionDelay: Duration = .seconds(6)

    /// What a scheduled pass waits for; each key has one timer.
    public enum Timer: Hashable, Sendable {
        /// A queued message, until its undo window has passed.
        case send(outboxID: Int64, accountID: Int64)
        /// The actions of an account, restarted by each new action.
        case actions(accountID: Int64)

        /// The account the pass is for.
        var accountID: Int64 {
            switch self {
            case .send(_, let accountID), .actions(let accountID):
                return accountID
            }
        }
    }

    /// Accounts whose pass is running.
    public private(set) var running: Set<Int64> = []
    /// Accounts whose last pass could not reach the server (cleared by the next pass that does).
    public private(set) var offlineAccounts: Set<Int64> = []
    /// Called after each pass with the account, how it ended and how long it took.
    @ObservationIgnored var onDelivered: (@MainActor (Int64, DeliveryOutcome, Duration) async -> Void)?
    /// Finds an account by id (for its address, the secret's key).
    @ObservationIgnored var account: (@MainActor (Int64) -> AccountInfo?)?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where secrets come from.
    @ObservationIgnored private let secrets: SecretStore
    /// How to wait (tests drive it by hand).
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Pending timers by key, each with a token so a finished timer removes only itself.
    @ObservationIgnored private var timers: [Timer: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Accounts with a follow-up pass requested while a pass ran.
    @ObservationIgnored private var followUps: Set<Int64> = []
    /// Running passes by account.
    @ObservationIgnored private var passes: [Int64: Task<Void, Never>] = [:]
    /// Accounts being removed, or removed in this run: no pass starts for
    /// them and a running pass's outcome is dropped.
    @ObservationIgnored private var removing: Set<Int64> = []
    /// Whether passes run at all (off in a snapshot run).
    @ObservationIgnored private let isOn: Bool

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - secrets: Where secrets come from.
    ///   - isOn: Whether it runs at all; a snapshot run has it off.
    ///   - sleep: How to wait; defaults to `Task.sleep(for:)` (see ``RealSleep``).
    public init(
        service: MailService, secrets: SecretStore, isOn: Bool = true,
        sleep: @escaping @Sendable (Duration) async throws -> Void = RealSleep.wait
    ) {
        self.service = service
        self.secrets = secrets
        self.isOn = isOn
        self.sleep = sleep
    }

    /// What is waiting to be delivered: one timer per queued message
    /// still in its undo window and per account with actions to send.
    public var pending: [Timer] {
        Array(timers.keys)
    }

    /// Deliver an account after a wait; a timer with the same key restarts.
    /// Nothing is scheduled for an account being removed.
    ///
    /// - Parameters:
    ///   - timer: What the pass waits for.
    ///   - delay: How long to wait.
    public func schedule(_ timer: Timer, after delay: Duration) {
        guard isOn, !removing.contains(timer.accountID) else {
            return
        }
        timers[timer]?.task.cancel()
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        let token: UUID = UUID()
        let task: Task<Void, Never> = Task { @MainActor [weak self] in
            let fired: Bool = (try? await sleep(delay)) != nil && !Task.isCancelled
            guard let self else {
                return
            }
            if self.timers[timer]?.token == token {
                self.timers[timer] = nil
            }
            if fired {
                self.deliver(timer.accountID)
            }
        }
        timers[timer] = (token, task)
    }

    /// Drop a pending timer (a send taken back within its window).
    ///
    /// - Parameter timer: The timer.
    public func cancel(_ timer: Timer) {
        timers.removeValue(forKey: timer)?.task.cancel()
    }

    /// Drop the pending timer of a queued message (a send taken back within its window).
    ///
    /// - Parameter outboxID: The outbox entry.
    public func cancelSend(outboxID: Int64) {
        for timer in timers.keys {
            switch timer {
            case .send(let id, _) where id == outboxID:
                cancel(timer)
            case .send, .actions:
                continue
            }
        }
    }

    /// Run a pass for an account now, or once more after the running one;
    /// nothing for an account being removed.
    ///
    /// - Parameter accountID: The account.
    public func deliver(_ accountID: Int64) {
        guard isOn, !removing.contains(accountID) else {
            return
        }
        guard !running.contains(accountID) else {
            followUps.insert(accountID)
            return
        }
        running.insert(accountID)
        passes[accountID] = Task { @MainActor [weak self] in
            await self?.pass(accountID)
        }
    }

    /// Run a pass for each account now and wait until none of them has a
    /// pass running or a follow-up left.
    ///
    /// - Parameter accountIDs: The accounts.
    public func deliverAndWait(_ accountIDs: Set<Int64>) async {
        for accountID in accountIDs.sorted() {
            deliver(accountID)
        }
        while let pass = accountIDs.lazy.compactMap({ self.passes[$0] }).first {
            await pass.value
        }
    }

    /// Wait until no timer or pass is left (tests).
    public func waitUntilIdle() async {
        while true {
            let pending: [Task<Void, Never>] = timers.values.map(\.task) + Array(passes.values)
            guard !pending.isEmpty else {
                return
            }
            for task in pending {
                await task.value
            }
            await Task.yield()
        }
    }

    /// One pass: read the secret and deliver off the main thread, report,
    /// then run a follow-up if one was requested meanwhile. The outcome of
    /// an account whose removal began meanwhile is dropped.
    ///
    /// - Parameter accountID: The account.
    private func pass(_ accountID: Int64) async {
        if let email = account?(accountID)?.email {
            let service: MailService = self.service
            let secrets: SecretStore = self.secrets
            let started: ContinuousClock.Instant = ContinuousClock.now
            let outcome: DeliveryOutcome?
            do {
                let summary: DeliverySummary? = try await Background.run { () throws -> DeliverySummary? in
                    guard let secret = secrets.secret(for: email) else {
                        return nil
                    }
                    return try service.deliver(accountId: accountID, secret: secret)
                }
                outcome = summary.map { .delivered($0) }
            } catch {
                outcome = .failed(SyncFailure.classify(error), message: ErrorText.describe(error))
            }
            if let outcome, !removing.contains(accountID) {
                switch outcome {
                case .failed(.offline, _):
                    offlineAccounts.insert(accountID)
                case .delivered, .failed(.signIn, _), .failed(.missingSecret, _), .failed(.other, _):
                    offlineAccounts.remove(accountID)
                }
                await onDelivered?(accountID, outcome, ContinuousClock.now - started)
            }
        }
        running.remove(accountID)
        passes[accountID] = nil
        if followUps.remove(accountID) != nil {
            deliver(accountID)
        }
    }

    /// Mark an account as being removed: its timers are dropped, no pass
    /// starts for it from now on, and what its running pass reports is
    /// dropped (no offline state, no Activity entry). The mark stays after
    /// the removal, so a late report is dropped too, until `endRemoval`.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its running pass, to wait for; `nil` when none runs.
    public func beginRemoval(_ accountID: Int64) -> Task<Void, Never>? {
        removing.insert(accountID)
        for timer in timers.keys where timer.accountID == accountID {
            cancel(timer)
        }
        followUps.remove(accountID)
        offlineAccounts.remove(accountID)
        return passes[accountID]
    }

    /// Let an account deliver again: its removal failed, or a new account
    /// got the id of a removed one.
    ///
    /// - Parameter accountID: The account.
    public func endRemoval(_ accountID: Int64) {
        removing.remove(accountID)
    }
}
