import Foundation
import Observation
import KitteCore

/// Where one account's sync stands, for the banner and the status line.
public struct AccountSyncProgress: Equatable, Sendable {
    /// Running or stopped by a network error.
    public enum Phase: Equatable, Sendable {
        /// The sync call is running.
        case running
        /// The sync stopped on a network error part way; the next sync continues.
        case paused
    }

    /// The account.
    public let accountID: Int64
    /// Its name for the banner.
    public let accountName: String
    /// Running or paused.
    public var phase: Phase
    /// The mailbox being downloaded (from the last event).
    public var mailbox: String?
    /// Messages stored so far, account-wide; `nil` before the first event of the sync.
    public var done: UInt64?
    /// Messages on the server, account-wide; `nil` before the first event.
    public var total: UInt64?
    /// Whether the banner shows: a first sync, or more than `largeThreshold`
    /// messages remaining at the sync's first event.
    public var showsBanner: Bool
    /// Whether an event arrived during the current sync call.
    var sawEventThisSync: Bool

    /// Whether counts are known and not complete.
    public var isIncomplete: Bool {
        guard let done, let total else {
            return phase == .running && showsBanner
        }
        return done < total
    }

    /// The fraction downloaded, or `nil` before the first event (indeterminate).
    public var fraction: Double? {
        guard let done, let total, total > 0 else {
            return nil
        }
        return min(1, Double(done) / Double(total))
    }
}

/// The download banner's numbers: every account that shows a banner, added up.
public struct CombinedSyncProgress: Equatable, Sendable {
    /// Running while any of the accounts downloads; paused when all of them wait.
    public let phase: AccountSyncProgress.Phase
    /// Messages stored so far across the accounts; `nil` before any of them reported counts.
    public let done: UInt64?
    /// Messages on the servers across the accounts; `nil` before any of them reported counts.
    public let total: UInt64?

    /// The fraction downloaded, or `nil` before the first counts (indeterminate).
    public var fraction: Double? {
        guard let done, let total, total > 0 else {
            return nil
        }
        return min(1, Double(done) / Double(total))
    }
}

/// First-sync and catch-up progress across accounts.
///
/// A sync starts indeterminate; each `syncProgress` event brings account-wide
/// counts and the mailbox. The banner shows for an account's first sync, or
/// when more than 200 messages remain at the first event of a sync, so routine
/// syncs stay quiet in the status line. A sync that fails with a network error
/// part way pauses with its counts kept, and the next sync continues it.
@MainActor
@Observable
public final class SyncProgress {
    /// More than this many messages remaining makes a sync "large" (banner).
    public static let largeThreshold: UInt64 = 200

    /// Progress per account with a sync running or paused.
    public private(set) var accounts: [Int64: AccountSyncProgress] = [:]
    /// Accounts in the order their syncs started (for the banner and "next" note).
    public private(set) var order: [Int64] = []

    /// Create an empty model.
    public init() {}

    /// A sync call for an account starts.
    ///
    /// - Parameters:
    ///   - account: The account.
    ///   - isFirst: Whether it is the account's first sync (banner from the start).
    public func started(_ account: AccountInfo, isFirst: Bool) {
        let name: String = account.displayName.isEmpty ? account.email : account.displayName
        if var existing = accounts[account.id] {
            existing.phase = .running
            existing.sawEventThisSync = false
            existing.showsBanner = existing.showsBanner || isFirst
            accounts[account.id] = existing
        } else {
            accounts[account.id] = AccountSyncProgress(
                accountID: account.id, accountName: name, phase: .running, mailbox: nil, done: nil, total: nil,
                showsBanner: isFirst, sawEventThisSync: false)
            order.append(account.id)
        }
    }

    /// Record a progress event.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - mailbox: The mailbox being downloaded.
    ///   - done: Messages stored, account-wide.
    ///   - total: Messages on the server, account-wide.
    public func record(accountID: Int64, mailbox: String, done: UInt64, total: UInt64) {
        guard var state = accounts[accountID] else {
            return
        }
        if !state.sawEventThisSync, total > done, total - done > Self.largeThreshold {
            state.showsBanner = true
        }
        state.sawEventThisSync = true
        state.phase = .running
        state.mailbox = mailbox
        state.done = max(done, state.done ?? 0)
        state.total = total
        accounts[accountID] = state
    }

    /// A sync call for an account ended.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - failure: Why it failed, or `nil` on success.
    /// - Returns: Whether the banner was showing for it (a first or large sync).
    @discardableResult
    public func finished(_ accountID: Int64, failure: SyncFailure?) -> Bool {
        guard var state = accounts[accountID] else {
            return false
        }
        let wasLarge: Bool = state.showsBanner
        switch failure {
        case .some(.offline):
            if let done = state.done, let total = state.total, done < total {
                state.phase = .paused
                accounts[accountID] = state
                return wasLarge
            }
            remove(accountID)
        case .some(.signIn), .some(.missingSecret), .some(.other), .none:
            remove(accountID)
        }
        return wasLarge
    }

    /// The account the banner is about: the first running one that shows a
    /// banner, else the first paused one.
    public var banner: AccountSyncProgress? {
        banner(preferring: nil)
    }

    /// The account the banner is about, when several download at once: the
    /// preferred account (the one whose list is on screen) when it shows a
    /// banner, else the first running one, else the first paused one.
    ///
    /// - Parameter accountID: The account to prefer, if any.
    /// - Returns: The account's progress, or `nil` when no banner shows.
    public func banner(preferring accountID: Int64?) -> AccountSyncProgress? {
        let candidates: [AccountSyncProgress] = order.compactMap { accounts[$0] }.filter(\.showsBanner)
        if let accountID, let preferred = candidates.first(where: { $0.accountID == accountID }) {
            return preferred
        }
        return candidates.first { $0.phase == .running } ?? candidates.first
    }

    /// The banner's numbers when it shows: the counts of every account with
    /// a first or large sync running or paused, added up, so two accounts
    /// downloading at once read as one total. An account that has not
    /// reported counts yet adds nothing until it does.
    public var combinedBanner: CombinedSyncProgress? {
        let shown: [AccountSyncProgress] = order.compactMap { accounts[$0] }.filter(\.showsBanner)
        guard !shown.isEmpty else {
            return nil
        }
        let counted: [AccountSyncProgress] = shown.filter { $0.done != nil && $0.total != nil }
        let isRunning: Bool = shown.contains { $0.phase == .running }
        return CombinedSyncProgress(
            phase: isRunning ? .running : .paused,
            done: counted.isEmpty ? nil : counted.reduce(0) { $0 + ($1.done ?? 0) },
            total: counted.isEmpty ? nil : counted.reduce(0) { $0 + ($1.total ?? 0) })
    }

    /// The other accounts still to download, for "<names> start next".
    public var waitingNames: [String] {
        guard let banner else {
            return []
        }
        return waitingNames(besides: banner.accountID)
    }

    /// The accounts other than the banner's that still download.
    ///
    /// - Parameter accountID: The banner's account.
    /// - Returns: Their names, in start order.
    public func waitingNames(besides accountID: Int64) -> [String] {
        order.compactMap { accounts[$0] }
            .filter { $0.accountID != accountID && $0.showsBanner && $0.isIncomplete }
            .map(\.accountName)
    }

    /// Account-wide counts summed over running syncs with counts, for the status line.
    public var runningCounts: (done: UInt64, total: UInt64)? {
        let running: [AccountSyncProgress] = accounts.values.filter { $0.phase == .running && $0.done != nil }
        guard !running.isEmpty else {
            return nil
        }
        return (running.reduce(0) { $0 + ($1.done ?? 0) }, running.reduce(0) { $0 + ($1.total ?? 0) })
    }

    /// Whether any account has not downloaded everything (search may be incomplete).
    public var isIncomplete: Bool {
        accounts.values.contains(where: \.isIncomplete)
    }

    /// Whether a sync stopped part way and waits to continue.
    public var hasPaused: Bool {
        accounts.values.contains { $0.phase == .paused }
    }

    /// The status line text: "Syncing · 18,204 / 212,880" while counts are
    /// known, else the plain status.
    ///
    /// - Parameter status: The sync status.
    /// - Returns: The text.
    public func statusText(for status: SyncStatus) -> String {
        switch status {
        case .syncing:
            guard let counts = runningCounts else {
                return status.text
            }
            return "Syncing · \(Self.format(counts.done)) / \(Self.format(counts.total))"
        case .idle, .failed:
            return status.text
        }
    }

    /// A count with grouped digits ("212,880" in English).
    ///
    /// - Parameters:
    ///   - value: The count.
    ///   - locale: The locale for the separators.
    /// - Returns: The text.
    public static func format(_ value: UInt64, locale: Locale = .current) -> String {
        value.formatted(.number.grouping(.automatic).locale(locale))
    }

    /// Forget an account's progress.
    ///
    /// - Parameter accountID: The account.
    private func remove(_ accountID: Int64) {
        accounts[accountID] = nil
        order.removeAll { $0 == accountID }
    }
}
