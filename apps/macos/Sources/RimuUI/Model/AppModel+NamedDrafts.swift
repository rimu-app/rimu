import Foundation
import RimuCore

/// Asking about the drafts of an account to remove, and reading the answer.
/// A draft that a dialog named counts until it is discarded, deleted or
/// sent, whatever became of its editor (`NamedDrafts`).
extension AppModel {
    /// Open the Remove dialog, or change what an open one asks, and hold the
    /// editors of the drafts it names.
    ///
    /// - Parameter request: What it asks.
    func ask(_ request: RemovalRequest) {
        let ids: Set<UUID> = Set(request.drafts.map(\.id))
        settings.askToRemove(request, naming: openDrafts.filter { ids.contains($0.id) })
    }

    /// Whether a draft is still one the user may want to keep. Not one that
    /// was discarded, deleted from the list or sent, nor an emptied reply.
    ///
    /// - Parameter editor: The editor made last for it, open or not.
    /// - Returns: `true` for a draft with something in it.
    func isDraftLeft(_ editor: ComposeModel) -> Bool {
        editor.isWorthKeeping && !(editor.savedDraftID.map(compose.isGone) ?? false)
    }

    /// Read the user's answer to the Remove dialog at the moment the removal
    /// starts. It counts while that dialog is open, for the drafts it named:
    /// with another one by now, or another account to keep them, the dialog
    /// asks again.
    ///
    /// - Parameters:
    ///   - asked: What the dialog asked.
    ///   - question: Which dialog it was (`SettingsModel.removalQuestion`).
    ///   - keepsDrafts: Whether the drafts go to the account the dialog names.
    /// - Returns: What becomes of the drafts; `nil` when nothing may be removed.
    func answer(to asked: RemovalRequest, question: Int, keepsDrafts: Bool) -> RemovedDrafts? {
        guard settings.removalRequest == asked, settings.removalQuestion == question else {
            return nil
        }
        let now: RemovalRequest = removalRequest(for: asked.accountID)
        guard asked.covers(now), !keepsDrafts || now.keeper?.accountID == asked.keeper?.accountID else {
            ask(now)
            return nil
        }
        settings.namedDrafts.answer(Set(now.drafts.map(\.id)), of: asked.accountID)
        if keepsDrafts, let keeper = asked.keeper {
            return .move(to: keeper.accountID)
        }
        return .delete
    }

    /// A draft was saved or taken out of the Outbox. When its account is
    /// being removed its editor is held, so that it can be settled with the
    /// open ones, whether it is closed by then or not (`settleDrafts`).
    ///
    /// - Parameter editor: The draft's editor.
    func noteWritten(_ editor: ComposeModel) {
        if accountRemovals[editor.draft.accountID] != nil {
            settings.namedDrafts.noteWritten(editor, of: editor.draft.accountID)
        }
    }

    /// A waiting message became a saved draft, which has no editor. When its
    /// account is being removed it gets one, without a window, that is held.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft.
    ///   - accountID: The account the message was to be sent from.
    func noteTakenBack(_ draftID: Int64, of accountID: Int64) async {
        guard accountRemovals[accountID] != nil else {
            return
        }
        let service: MailService = self.service
        guard let info = try? await Background.run({ try service.loadDraft(draftId: draftID) }),
            compose.editors(ofDraft: draftID).isEmpty, !compose.isGone(draftID)
        else {
            return
        }
        let editor: ComposeModel = makeComposeModel(ComposeDraft(info: info), focus: .body, savedDraftID: draftID)
        editor.isCancelledMessage = true
        noteWritten(editor)
    }
}
