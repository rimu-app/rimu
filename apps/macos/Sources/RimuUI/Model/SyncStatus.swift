import Foundation
import RimuCore

/// Why a sync round failed, grouped by what the user can do about it.
public enum SyncFailure: Equatable, Sendable {
    /// The server refused the credentials.
    case signIn
    /// The network or server is unreachable; the next round retries.
    case offline
    /// No password or sign-in token in the Keychain or the development secrets file.
    case missingSecret(email: String)
    /// Anything else, with the core's detail.
    case other(message: String)

    /// Classify an error thrown by a sync round.
    ///
    /// - Parameter error: The error.
    /// - Returns: The failure group.
    public static func classify(_ error: Error) -> SyncFailure {
        guard let rimuError = error as? RimuError else {
            // Deliberate fallback: bridge-internal errors (UniFFI) and anything
            // else that is not a `RimuError` are shown with their description.
            return .other(message: error.localizedDescription)
        }
        switch rimuError {
        case .Login:
            return .signIn
        case .Network:
            return .offline
        case .NotFound(let message):
            return .other(message: message)
        case .Invalid(let message):
            return .other(message: message)
        case .Storage(let message):
            return .other(message: message)
        case .SenderChanged(let message):
            return .other(message: message)
        case .MailboxProtected(let message):
            return .other(message: message)
        case .MailboxBusy(let message):
            return .other(message: message)
        case .MailboxNameInvalid(_, let message):
            return .other(message: message)
        case .MailboxExists(let message):
            return .other(message: message)
        case .MailboxIntoItself(let message):
            return .other(message: message)
        }
    }

    /// The quiet one-line text for the status line.
    public var text: String {
        switch self {
        case .signIn:
            return "Sign-in failed"
        case .offline:
            return "Offline, will retry"
        case .missingSecret(let email):
            return "No saved sign-in for \(email)"
        case .other(let message):
            return "Sync failed: \(message)"
        }
    }
}

/// What the sidebar status line shows.
public enum SyncStatus: Equatable, Sendable {
    /// Nothing running; the time of the last good round, if any.
    case idle(lastSynced: Date?)
    /// A round is running.
    case syncing
    /// The last round failed.
    case failed(SyncFailure)

    /// The status line text.
    public var text: String {
        switch self {
        case .idle(let lastSynced):
            guard let lastSynced else {
                return "Not synced yet"
            }
            return "Up to date · \(lastSynced.formatted(date: .omitted, time: .shortened))"
        case .syncing:
            return "Syncing…"
        case .failed(let failure):
            return failure.text
        }
    }

    /// Whether the status is a failure (drawn in the warning colour).
    public var isFailure: Bool {
        switch self {
        case .idle, .syncing:
            return false
        case .failed:
            return true
        }
    }
}
