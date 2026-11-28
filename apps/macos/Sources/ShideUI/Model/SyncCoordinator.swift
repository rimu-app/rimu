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

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Where passwords come from.
    @ObservationIgnored private let passwords: PasswordStore
    /// The repeating schedule, if started.
    @ObservationIgnored private var scheduleTask: Task<Void, Never>?

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - passwords: The password lookup.
    public init(service: MailService, passwords: PasswordStore) {
        self.service = service
        self.passwords = passwords
    }

    /// Run one round for every account that can sync, one after another.
    ///
    /// Does nothing when a round is already running. The first failure is kept
    /// for the status line; later accounts are still synced.
    ///
    /// - Parameter accounts: The accounts to consider (those with `canSync`).
    /// - Returns: `true` when a round ran (so lists should be refreshed).
    @discardableResult
    public func syncAll(accounts: [AccountInfo]) async -> Bool {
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
        for account in syncable {
            let outcome: SyncFailure? = await syncOne(account)
            if outcome == nil {
                succeededAccounts.insert(account.id)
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
        let passwords: PasswordStore = self.passwords
        let accountID: Int64 = account.id
        let email: String = account.email
        do {
            let found: Bool = try await Background.run { () throws -> Bool in
                guard let password = passwords.password(for: email) else {
                    return false
                }
                _ = try service.sync(accountId: accountID, password: password)
                return true
            }
            return found ? nil : .missingPassword(email: email)
        } catch {
            return SyncFailure.classify(error)
        }
    }
}
