import Foundation
import ShideCore

/// The status at the end of an account row in Settings.
public enum AccountStatus: Equatable, Sendable {
    /// The server refused the saved sign-in.
    case signInExpired
    /// The account synced this many whole minutes ago (0: under a minute).
    case synced(minutesAgo: Int)

    /// "Sign-in expired", "Synced just now", "Synced 2 min ago".
    public var text: String {
        switch self {
        case .signInExpired:
            return "Sign-in expired"
        case .synced(let minutes):
            return minutes < 1 ? "Synced just now" : "Synced \(minutes) min ago"
        }
    }

    /// Whether it is shown in status/danger.
    public var isProblem: Bool {
        switch self {
        case .signInExpired:
            return true
        case .synced:
            return false
        }
    }
}

/// The wording of accounts in the Settings window.
public enum AccountText {
    /// The account's name: its display name, else its address.
    ///
    /// - Parameter account: The account.
    /// - Returns: The name.
    public static func name(of account: AccountInfo) -> String {
        account.displayName.isEmpty ? account.email : account.displayName
    }

    /// "<email> · Gmail · OAuth", "<email> · Gmail · app password" or "<email> · IMAP · app password".
    ///
    /// - Parameter account: The account.
    /// - Returns: The subtitle.
    public static func subtitle(of account: AccountInfo) -> String {
        switch account.auth {
        case .google:
            return "\(account.email) · Gmail · OAuth"
        case .password:
            return "\(account.email) · \(account.usesLabels ? "Gmail" : "IMAP") · app password"
        }
    }

    /// The row status: a refused sign-in first, then how long ago it synced.
    ///
    /// - Parameters:
    ///   - signInFailed: Whether the server refused its sign-in (sync or live updates).
    ///   - lastSynced: When it last synced in this run, if it did.
    ///   - now: The current time.
    /// - Returns: The status, or `nil` when there is nothing to say.
    public static func status(signInFailed: Bool, lastSynced: Date?, now: Date = Date()) -> AccountStatus? {
        if signInFailed {
            return .signInExpired
        }
        guard let lastSynced else {
            return nil
        }
        return .synced(minutesAgo: max(0, Int(now.timeIntervalSince(lastSynced) / 60)))
    }
}
