import Foundation
import Observation
import RimuCore

/// What one account's sync call did, for the Activity log.
public struct SyncReport: Sendable {
    /// The account.
    public let accountID: Int64
    /// Its name.
    public let accountName: String
    /// How the call ended.
    public let outcome: SyncRoundOutcome
    /// How long the call took.
    public let duration: Duration
    /// Whether it was a first or large sync (an import: it never notifies).
    public let isLarge: Bool
}

/// Runs sync rounds per account and publishes the status line.
///
/// Each account syncs independently: rounds of different accounts run at
/// the same time (each blocking bridge call off the main thread), and an
/// account never runs two rounds at once. A long first download of one
/// account therefore never holds back another. A schedule repeats the
/// rounds (every five minutes in the app); each start skips the accounts
/// already mid-round. An account being removed starts no round, and what its
/// running round reports is dropped (`beginRemoval`).
@MainActor
@Observable
public final class SyncCoordinator {
    /// The status line state: syncing while any account runs; once all are
    /// idle, the first failure in account order, else idle with the latest time.
    public private(set) var status: SyncStatus = .idle(lastSynced: nil)
    /// The accounts whose round is running.
    public private(set) var syncingAccounts: Set<Int64> = []
    /// Accounts whose last round succeeded (live updates start for these).
    public private(set) var succeededAccounts: Set<Int64> = []
    /// Accounts whose last round was refused at sign-in (the status line offers Fix…).
    public private(set) var signInFailedAccounts: Set<Int64> = []
    /// When each account last synced successfully in this run (in memory only).
    public private(set) var lastSynced: [Int64: Date] = [:]
    /// How each account's last round failed; absent after a successful round.
    public private(set) var failures: [Int64: SyncFailure] = [:]
    /// Accounts whose last round completed a first or large sync (their
    /// notification high-water mark moves to the newest message); an
    /// account leaves the set when its next round starts.
    public private(set) var completedLargeSyncs: Set<Int64> = []
    /// First-sync and catch-up progress, fed by `syncProgress` events.
    public let progress: SyncProgress = SyncProgress()
    /// Called on the main actor when each account's round ends, after the
    /// bookkeeping (the Activity log, notifications, refreshes, live updates).
    @ObservationIgnored public var onAccountSynced: (@MainActor (SyncReport) async -> Void)?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where secrets come from.
    @ObservationIgnored private let secrets: SecretStore
    /// The repeating schedule, if started.
    @ObservationIgnored private var scheduleTask: Task<Void, Never>?
    /// The accounts in sidebar order, for the status's failure precedence.
    @ObservationIgnored private var accountOrder: [Int64] = []
    /// Each account's running round.
    @ObservationIgnored private var rounds: [Int64: Task<Void, Never>] = [:]
    /// Accounts being removed, or removed in this run: no round starts for
    /// them and a running round's result is dropped.
    @ObservationIgnored private var removing: Set<Int64> = []
    /// Whether rounds run at all (off in a snapshot run).
    @ObservationIgnored private let isOn: Bool

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - secrets: The password lookup.
    ///   - isOn: Whether it runs at all; a snapshot run has it off.
    public init(service: MailService, secrets: SecretStore, isOn: Bool = true) {
        self.service = service
        self.secrets = secrets
        self.isOn = isOn
    }

    /// Whether any account is syncing.
    public var isSyncing: Bool {
        !syncingAccounts.isEmpty
    }

    /// Start a round for every account that can sync and is idle (accounts
    /// already mid-round, and accounts being removed, are skipped), all at
    /// once, and wait for the rounds this call started. Each round's completion work (`onAccountSynced`)
    /// runs as soon as that round ends.
    ///
    /// - Parameters:
    ///   - accounts: The accounts to consider (those with `canSync`), in sidebar order.
    ///   - firstSync: Accounts syncing for the first time (the banner shows at once).
    /// - Returns: `true` when this call started at least one round.
    @discardableResult
    public func syncAll(accounts: [AccountInfo], firstSync: Set<Int64> = []) async -> Bool {
        guard isOn else {
            return false
        }
        if accounts.count > 1 {
            accountOrder = accounts.map(\.id)
        } else {
            accountOrder += accounts.map(\.id).filter { !accountOrder.contains($0) }
        }
        let starting: [AccountInfo] = accounts.filter {
            $0.canSync && !syncingAccounts.contains($0.id) && !removing.contains($0.id)
        }
        guard !starting.isEmpty else {
            return false
        }
        for account in starting {
            syncingAccounts.insert(account.id)
            completedLargeSyncs.remove(account.id)
            progress.started(account, isFirst: firstSync.contains(account.id))
        }
        updateStatus()
        let started: [Task<Void, Never>] = starting.map { account in
            let isFirst: Bool = firstSync.contains(account.id)
            let round: Task<Void, Never> = Task { @MainActor in
                await self.round(account, isFirst: isFirst)
            }
            rounds[account.id] = round
            return round
        }
        for round in started {
            await round.value
        }
        return true
    }

    /// One account's round: the blocking sync off the main thread, then its
    /// bookkeeping, the status and the completion work. The result of an
    /// account whose removal began meanwhile is dropped: it only stops
    /// counting as syncing.
    ///
    /// - Parameters:
    ///   - account: The account (marked syncing by the caller).
    ///   - isFirst: Whether it is the account's first sync.
    private func round(_ account: AccountInfo, isFirst: Bool) async {
        let started: ContinuousClock.Instant = ContinuousClock.now
        let result: SyncRoundOutcome = await syncOne(account)
        let duration: Duration = ContinuousClock.now - started
        rounds[account.id] = nil
        guard !removing.contains(account.id) else {
            progress.finished(account.id, failure: nil)
            syncingAccounts.remove(account.id)
            updateStatus()
            return
        }
        let outcome: SyncFailure?
        switch result {
        case .synced:
            outcome = nil
        case .failed(let failure, _):
            outcome = failure
        }
        let wasLarge: Bool = progress.finished(account.id, failure: outcome) || isFirst
        failures[account.id] = outcome
        if outcome == .signIn {
            signInFailedAccounts.insert(account.id)
        } else {
            signInFailedAccounts.remove(account.id)
        }
        if outcome == nil {
            succeededAccounts.insert(account.id)
            lastSynced[account.id] = Date()
            if wasLarge {
                completedLargeSyncs.insert(account.id)
            }
        } else {
            succeededAccounts.remove(account.id)
        }
        syncingAccounts.remove(account.id)
        updateStatus()
        await onAccountSynced?(
            SyncReport(
                accountID: account.id, accountName: AccountText.name(of: account), outcome: result, duration: duration,
                isLarge: wasLarge))
    }

    /// Recompute the status line from the per-account state.
    private func updateStatus() {
        status = Self.aggregate(syncing: syncingAccounts, failures: failures, lastSynced: lastSynced, order: accountOrder)
    }

    /// The status line for per-account state: syncing while any account
    /// runs; with all idle, the failure of the first failed account in
    /// sidebar order (then any other), else idle with the latest success.
    ///
    /// - Parameters:
    ///   - syncing: The accounts mid-round.
    ///   - failures: Each account's last failure.
    ///   - lastSynced: Each account's last success.
    ///   - order: The accounts in sidebar order.
    /// - Returns: The status.
    static func aggregate(
        syncing: Set<Int64>, failures: [Int64: SyncFailure], lastSynced: [Int64: Date], order: [Int64]
    ) -> SyncStatus {
        guard syncing.isEmpty else {
            return .syncing
        }
        let ordered: [Int64] = order + failures.keys.filter { !order.contains($0) }.sorted()
        if let failure = ordered.lazy.compactMap({ failures[$0] }).first {
            return .failed(failure)
        }
        return .idle(lastSynced: lastSynced.values.max())
    }

    /// Mark an account as being removed: no round starts for it from now
    /// on, and what its running round reports is dropped (no failure, no
    /// completion work, so no Activity entry or notification). The mark stays
    /// after the removal, so a late report is dropped too, until
    /// `endRemoval`.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its running round, to wait for; `nil` when none runs.
    public func beginRemoval(_ accountID: Int64) -> Task<Void, Never>? {
        removing.insert(accountID)
        return rounds[accountID]
    }

    /// Let an account sync again: its removal failed, or a new account got
    /// the id of a removed one.
    ///
    /// - Parameter accountID: The account.
    public func endRemoval(_ accountID: Int64) {
        removing.remove(accountID)
    }

    /// Whether an account is being removed or was removed in this run.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` between `beginRemoval` and `endRemoval`.
    public func isRemoving(_ accountID: Int64) -> Bool {
        removing.contains(accountID)
    }

    /// Forget everything known about an account (a removed account),
    /// a paused download included.
    ///
    /// - Parameter accountID: The account.
    public func forget(_ accountID: Int64) {
        progress.finished(accountID, failure: nil)
        succeededAccounts.remove(accountID)
        signInFailedAccounts.remove(accountID)
        completedLargeSyncs.remove(accountID)
        lastSynced[accountID] = nil
        failures[accountID] = nil
        accountOrder.removeAll { $0 == accountID }
        updateStatus()
    }

    /// Start repeating rounds. Replaces an earlier schedule.
    ///
    /// - Parameters:
    ///   - interval: Time between rounds.
    ///   - round: Called after each interval on the main actor; it syncs and refreshes.
    public func startSchedule(every interval: Duration, round: @escaping @MainActor () async -> Void) {
        scheduleTask?.cancel()
        guard isOn else {
            return
        }
        scheduleTask = Task { @MainActor in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                await round()
            }
        }
    }

    /// Stop the repeating schedule.
    public func stopSchedule() {
        scheduleTask?.cancel()
        scheduleTask = nil
    }

    /// Sync one account off the main thread.
    ///
    /// - Parameter account: The account.
    /// - Returns: The core's summary, or the failure with its raw message.
    private func syncOne(_ account: AccountInfo) async -> SyncRoundOutcome {
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        let accountID: Int64 = account.id
        let email: String = account.email
        let auth: AuthMethod = account.auth
        do {
            let summary: SyncSummary? = try await Background.run { () throws -> SyncSummary? in
                guard let secret = secrets.secret(for: email) else {
                    return nil
                }
                // Whatever the round's outcome: a refresh token replaced during it goes to the Keychain.
                defer { SecretRotation.keep(secret, auth: auth, for: email, service: service, secrets: secrets) }
                return try service.sync(accountId: accountID, secret: secret)
            }
            guard let summary else {
                return .failed(.missingSecret(email: email), message: nil)
            }
            return .synced(summary)
        } catch {
            return .failed(SyncFailure.classify(error), message: ErrorText.describe(error))
        }
    }
}
