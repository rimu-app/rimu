import Foundation
import Observation
import ShideCore

/// Runs sync rounds for every syncable account and publishes the status line.
///
/// Rounds run off the main thread; only one runs at a time. A schedule repeats
/// them (every five minutes in the app).
@MainActor
@Observable
public final class SyncCoordinator {
    /// The status line state.
    public private(set) var status: SyncStatus = .idle(lastSynced: nil)
    /// Whether a round is running.
    public private(set) var isSyncing: Bool = false
    /// Accounts whose last round succeeded (live updates start for these).
    public private(set) var succeededAccounts: Set<Int64> = []
    /// Accounts whose last round was refused at sign-in (the status line offers Fix…).
    public private(set) var signInFailedAccounts: Set<Int64> = []
    /// When each account last synced successfully in this run (in memory only).
    public private(set) var lastSynced: [Int64: Date] = [:]
    /// How each account's last round failed; absent after a successful round.
    public private(set) var failures: [Int64: SyncFailure] = [:]
    /// Accounts whose last round completed a first or large sync (their
    /// notification high-water mark moves to the newest message).
    public private(set) var completedLargeSyncs: Set<Int64> = []
    /// First-sync and catch-up progress, fed by `syncProgress` events.
    public let progress: SyncProgress = SyncProgress()

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where secrets come from.
    @ObservationIgnored private let secrets: SecretStore
    /// The repeating schedule, if started.
    @ObservationIgnored private var scheduleTask: Task<Void, Never>?

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - secrets: The password lookup.
    public init(service: MailService, secrets: SecretStore) {
        self.service = service
        self.secrets = secrets
    }

    /// Run one round for every account that can sync, one after another.
    ///
    /// Does nothing when a round is already running. The first failure is kept
    /// for the status line; later accounts are still synced.
    ///
    /// - Parameters:
    ///   - accounts: The accounts to consider (those with `canSync`).
    ///   - firstSync: Accounts syncing for the first time (the banner shows at once).
    /// - Returns: `true` when a round ran (so lists should be refreshed).
    @discardableResult
    public func syncAll(accounts: [AccountInfo], firstSync: Set<Int64> = []) async -> Bool {
        guard !isSyncing else {
            return false
        }
        let syncable: [AccountInfo] = accounts.filter(\.canSync)
        guard !syncable.isEmpty else {
            return false
        }
        isSyncing = true
        status = .syncing
        var failure: SyncFailure?
        completedLargeSyncs = []
        for account in syncable {
            progress.started(account, isFirst: firstSync.contains(account.id))
        }
        for account in syncable {
            let outcome: SyncFailure? = await syncOne(account)
            let wasLarge: Bool = progress.finished(account.id, failure: outcome)
            failures[account.id] = outcome
            if outcome == .signIn {
                signInFailedAccounts.insert(account.id)
            } else {
                signInFailedAccounts.remove(account.id)
            }
            if outcome == nil {
                succeededAccounts.insert(account.id)
                lastSynced[account.id] = Date()
                if wasLarge || firstSync.contains(account.id) {
                    completedLargeSyncs.insert(account.id)
                }
            } else {
                succeededAccounts.remove(account.id)
            }
            if failure == nil {
                failure = outcome
            }
        }
        isSyncing = false
        if let failure {
            status = .failed(failure)
        } else {
            status = .idle(lastSynced: Date())
        }
        return true
    }

    /// Forget everything known about an account (a removed account).
    ///
    /// - Parameter accountID: The account.
    public func forget(_ accountID: Int64) {
        succeededAccounts.remove(accountID)
        signInFailedAccounts.remove(accountID)
        completedLargeSyncs.remove(accountID)
        lastSynced[accountID] = nil
        failures[accountID] = nil
    }

    /// Start repeating rounds. Replaces an earlier schedule.
    ///
    /// - Parameters:
    ///   - interval: Time between rounds.
    ///   - round: Called after each interval on the main actor; it syncs and refreshes.
    public func startSchedule(every interval: Duration, round: @escaping @MainActor () async -> Void) {
        scheduleTask?.cancel()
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
    /// - Returns: The failure, or `nil` on success.
    private func syncOne(_ account: AccountInfo) async -> SyncFailure? {
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        let accountID: Int64 = account.id
        let email: String = account.email
        do {
            let found: Bool = try await Background.run { () throws -> Bool in
                guard let secret = secrets.secret(for: email) else {
                    return false
                }
                _ = try service.sync(accountId: accountID, secret: secret)
                return true
            }
            return found ? nil : .missingSecret(email: email)
        } catch {
            return SyncFailure.classify(error)
        }
    }
}
