import Foundation

/// An action that failed, shown in the Figma "Error toast" (component
/// 133:200): the alert icon in status/danger, the message and "Retry". It
/// stays until Retry works or another toast replaces it. It shows in the
/// window its action was taken in (`showsInSettings`).
public enum ErrorToast: Equatable, Sendable {
    /// "Always for this sender" or "Stop" could not be stored.
    case ruleNotSaved
    /// The forward draft could not be made.
    case forwardNotStarted
    /// A quick reply's draft could not be saved.
    case draftNotSaved
    /// A mail rule could not be saved (the rule editor in Settings › Rules).
    case mailRuleNotSaved

    /// The message.
    public var message: String {
        switch self {
        case .ruleNotSaved, .mailRuleNotSaved:
            return "Couldn't save the rule"
        case .forwardNotStarted:
            return "Couldn't start forwarding"
        case .draftNotSaved:
            return "Couldn't save the draft"
        }
    }

    /// The action's label.
    public var action: String {
        switch self {
        case .ruleNotSaved, .forwardNotStarted, .draftNotSaved, .mailRuleNotSaved:
            return "Retry"
        }
    }

    /// Whether the toast shows in the Settings window (where its action was
    /// taken) rather than in the main window.
    public var showsInSettings: Bool {
        switch self {
        case .mailRuleNotSaved:
            return true
        case .ruleNotSaved, .forwardNotStarted, .draftNotSaved:
            return false
        }
    }
}

extension AppModel {
    /// Show an error toast with what its Retry repeats; it replaces an undo offer.
    ///
    /// - Parameters:
    ///   - toast: The failure.
    ///   - retry: Repeats the same change.
    func showErrorToast(_ toast: ErrorToast, retry: @escaping @MainActor () async -> Void) {
        undo.dismiss()
        errorRetry = retry
        errorToast = toast
    }

    /// Retry the failed change (the toast's action). The toast goes; a new
    /// failure shows it again.
    public func retryErrorToast() async {
        guard let retry = errorRetry else {
            return
        }
        errorToast = nil
        errorRetry = nil
        await retry()
    }

    /// Hide the error toast (another toast replaced it).
    func clearErrorToast() {
        errorToast = nil
        errorRetry = nil
    }
}
