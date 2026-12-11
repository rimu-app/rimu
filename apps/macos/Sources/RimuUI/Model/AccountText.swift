import Foundation
import RimuCore

/// What the app knows about an account's syncing, for its status in Settings.
public struct AccountSyncFacts: Equatable, Sendable {
    /// The server refused its sign-in (sync or live updates).
    public var signInFailed: Bool
    /// A sync round is running for it.
    public var isSyncing: Bool
    /// The server could not be reached (last round, or the live connection dropped).
    public var isOffline: Bool
    /// Its last round failed for another reason.
    public var failed: Bool
    /// When it last synced in this run, if it did.
    public var lastSynced: Date?

    /// Describe an account's syncing.
    ///
    /// - Parameters:
    ///   - signInFailed: The server refused its sign-in.
    ///   - isSyncing: A round is running.
    ///   - isOffline: The server could not be reached.
    ///   - failed: The last round failed otherwise.
    ///   - lastSynced: The last successful sync.
    public init(
        signInFailed: Bool = false, isSyncing: Bool = false, isOffline: Bool = false, failed: Bool = false,
        lastSynced: Date? = nil
    ) {
        self.signInFailed = signInFailed
        self.isSyncing = isSyncing
        self.isOffline = isOffline
        self.failed = failed
        self.lastSynced = lastSynced
    }
}

/// The status at the end of an account row in Settings (Figma "Sync status wording").
public enum AccountStatus: Equatable, Sendable {
    /// A sync round is running.
    case syncing
    /// Synced under a minute ago.
    case syncedJustNow
    /// Synced 1–59 minutes ago.
    case syncedMinutes(Int)
    /// Synced 1–23 hours ago.
    case syncedHours(Int)
    /// Synced the day before.
    case syncedYesterday
    /// Synced earlier, on this day ("Nov 27").
    case syncedOn(String)
    /// Not synced in this run.
    case notSyncedYet
    /// No connection.
    case offline
    /// The server refused the saved sign-in.
    case signInExpired
    /// The last round failed for another reason.
    case syncFailed

    /// The status text.
    public var text: String {
        switch self {
        case .syncing: return "Syncing…"
        case .syncedJustNow: return "Synced just now"
        case .syncedMinutes(let minutes): return "Synced \(minutes) min ago"
        case .syncedHours(let hours): return "Synced \(hours) h ago"
        case .syncedYesterday: return "Synced yesterday"
        case .syncedOn(let day): return "Synced \(day)"
        case .notSyncedYet: return "Not synced yet"
        case .offline: return "Offline"
        case .signInExpired: return "Sign-in expired"
        case .syncFailed: return "Sync failed"
        }
    }

    /// Whether it is shown in status/danger (Sign-in expired, Sync failed).
    public var isProblem: Bool {
        switch self {
        case .signInExpired, .syncFailed:
            return true
        case .syncing, .syncedJustNow, .syncedMinutes, .syncedHours, .syncedYesterday, .syncedOn, .notSyncedYet, .offline:
            return false
        }
    }
}

/// The wording of accounts in the Settings window.
public enum AccountText {
    /// The account's name wherever the app shows one: its label, else its
    /// display name (the name on sent mail), else its address.
    ///
    /// - Parameter account: The account.
    /// - Returns: The name.
    public static func name(of account: AccountInfo) -> String {
        account.label.isEmpty ? labelPrompt(of: account) : account.label
    }

    /// What an account without a label is called, shown as the Label field's
    /// placeholder: its display name, else its address.
    ///
    /// - Parameter account: The account.
    /// - Returns: The name.
    public static func labelPrompt(of account: AccountInfo) -> String {
        account.displayName.isEmpty ? account.email : account.displayName
    }

    /// "<email> · Gmail · Google sign-in", "<email> · Outlook · Microsoft sign-in",
    /// "<email> · Gmail · app password" or "<email> · IMAP · app password".
    ///
    /// - Parameter account: The account.
    /// - Returns: The subtitle.
    public static func subtitle(of account: AccountInfo) -> String {
        switch account.auth {
        case .google:
            return "\(account.email) · Gmail · Google sign-in"
        case .microsoft:
            return "\(account.email) · Outlook · Microsoft sign-in"
        case .password:
            return "\(account.email) · \(account.usesLabels ? "Gmail" : "IMAP") · app password"
        }
    }

    /// The row status. Precedence: a refused sign-in, a running sync, no
    /// connection, another failure, then how long ago it synced (just now,
    /// minutes, hours, yesterday, the date), else not synced yet.
    ///
    /// - Parameters:
    ///   - facts: The account's syncing.
    ///   - now: The current time.
    ///   - calendar: The calendar days are counted in.
    ///   - locale: The locale dates are written in.
    /// - Returns: The status.
    public static func status(
        _ facts: AccountSyncFacts, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> AccountStatus {
        if facts.signInFailed {
            return .signInExpired
        }
        if facts.isSyncing {
            return .syncing
        }
        if facts.isOffline {
            return .offline
        }
        if facts.failed {
            return .syncFailed
        }
        guard let lastSynced = facts.lastSynced else {
            return .notSyncedYet
        }
        let minutes: Int = max(0, Int(now.timeIntervalSince(lastSynced) / 60))
        if minutes < 1 {
            return .syncedJustNow
        }
        if minutes < 60 {
            return .syncedMinutes(minutes)
        }
        if minutes < 24 * 60 {
            return .syncedHours(minutes / 60)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(lastSynced, inSameDayAs: yesterday) {
            return .syncedYesterday
        }
        let style: Date.FormatStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day()
        return .syncedOn(lastSynced.formatted(style))
    }
}
