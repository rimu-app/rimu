import Foundation

/// An action that failed, shown in the Figma "Error toast" (component
/// 133:200): the alert icon in status/danger, the message and "Retry" (none
/// for a refused folder change, Figma "35 · Folder management"; "Details"
/// for a lost Undo). It stays until its action is used or another toast
/// replaces it. It shows in the window
/// its action was taken in (`showsInSettings`).
public enum ErrorToast: Equatable, Sendable {
    /// "Always for this sender" or "Stop" could not be stored.
    case ruleNotSaved
    /// The forward draft could not be made.
    case forwardNotStarted
    /// A quick reply's draft could not be saved.
    case draftNotSaved
    /// A quick reply's draft could not be discarded (Trash): the saved
    /// draft could not be deleted.
    case draftNotDiscarded
    /// A mail rule could not be saved (Settings › Rules: the editor, a move, Undo of a removal).
    case mailRuleNotSaved
    /// The server refused to create, rename or delete a folder: the message
    /// says which and why ("Rename failed: <reason>"); there is no Retry.
    case folderFailed(String)
    /// An Undo that was accepted had to be given up: the message says of
    /// what ("Couldn't move 1 message back to Inbox"); "Details" opens its
    /// row in the Activity window.
    case undoLost(String)

    /// The message.
    public var message: String {
        switch self {
        case .ruleNotSaved, .mailRuleNotSaved:
            return "Couldn't save the rule"
        case .forwardNotStarted:
            return "Couldn't start forwarding"
        case .draftNotSaved:
            return "Couldn't save the draft"
        case .draftNotDiscarded:
            return "Couldn't discard the draft"
        case .folderFailed(let message), .undoLost(let message):
            return message
        }
    }

    /// The action's label, or `nil` for a toast without one.
    public var action: String? {
        switch self {
        case .ruleNotSaved, .forwardNotStarted, .draftNotSaved, .draftNotDiscarded, .mailRuleNotSaved:
            return "Retry"
        case .undoLost:
            return "Details"
        case .folderFailed:
            return nil
        }
    }

    /// Whether the toast shows in the Settings window (where its action was
    /// taken) rather than in the main window.
    public var showsInSettings: Bool {
        switch self {
        case .mailRuleNotSaved:
            return true
        case .ruleNotSaved, .forwardNotStarted, .draftNotSaved, .draftNotDiscarded, .folderFailed, .undoLost:
            return false
        }
    }

    /// Whether what Retry repeats opens an editor: the keys after it are typed (`EditorsAhead`).
    var retryOpensEditor: Bool {
        switch self {
        case .forwardNotStarted:
            return true
        case .ruleNotSaved, .draftNotSaved, .draftNotDiscarded, .mailRuleNotSaved, .folderFailed, .undoLost:
            return false
        }
    }
}

extension AppModel {
    /// Show an error toast with what its action does; it replaces an undo offer.
    ///
    /// - Parameters:
    ///   - toast: The failure.
    ///   - draft: The saved draft the toast is about, if it is about one.
    ///   - source: What failed, for `withdrawErrorToast(about:)`.
    ///   - retry: Repeats the same change, or shows the details of a lost Undo.
    func showErrorToast(
        _ toast: ErrorToast, draft: Int64? = nil, about source: UUID? = nil, retry: @escaping @MainActor () async -> Void
    ) {
        undo.dismiss()
        errorRetry = retry
        errorToastDraft = draft
        errorToastSource = source
        errorToast = toast
    }

    /// Take away "Couldn't discard the draft" when it is about this
    /// saved draft: the draft was written, deleted, sent or queued, an
    /// operation took it, or its editor left the screen, so the Retry
    /// would act on something else than what Trash was pressed on.
    ///
    /// - Parameter draftID: The saved draft.
    func retireDiscardRetry(ofDraft draftID: Int64) {
        if errorToast == .draftNotDiscarded, errorToastDraft == draftID {
            clearErrorToast()
        }
    }

    /// Take the error toast away when it is about something that is over: its
    /// Retry would act on something else. Any other toast stays.
    ///
    /// - Parameter source: What failed.
    func withdrawErrorToast(about source: UUID) {
        if errorToastSource == source {
            clearErrorToast()
        }
    }

    /// Carry out `retryErrorToast` from a click, unless the mail it is about
    /// is out of reach. A toast of Settings is shown there, where nothing is over it.
    ///
    /// - Returns: The task.
    @discardableResult
    func startRetryingError() -> Task<Void, Never> {
        guard errorToast?.showsInSettings == true || acceptsClickInFront() else {
            return Task {}
        }
        guard errorToast?.retryOpensEditor == true else {
            return Task { await retryErrorToast() }
        }
        return startOpeningEditor { Task { await retryErrorToast() } }
    }

    /// Carry out the toast's action: retry the failed change, or show the
    /// details of a lost Undo. The toast goes; a new failure shows it again.
    public func retryErrorToast() async {
        guard let retry = errorRetry else {
            return
        }
        errorToast = nil
        errorRetry = nil
        errorToastDraft = nil
        errorToastSource = nil
        await retry()
    }

    /// Show a failure that has nothing to retry: the error toast without an
    /// action, which replaces an undo offer and stays until another toast.
    ///
    /// - Parameter message: The failure ("Rename failed: <reason>").
    func showFailure(_ message: String) {
        undo.dismiss()
        errorRetry = nil
        errorToastDraft = nil
        errorToastSource = nil
        errorToast = .folderFailed(message)
    }

    /// Hide the error toast (another toast replaced it).
    func clearErrorToast() {
        errorToast = nil
        errorRetry = nil
        errorToastDraft = nil
        errorToastSource = nil
    }
}
