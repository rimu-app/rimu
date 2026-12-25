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

    /// A draft is being saved, closed or sent, was saved, or was taken out of
    /// the Outbox. When an account it is or was in, or that a save writes it
    /// to right now, is being removed its editor is held, so that it can be
    /// settled with the open ones, whether it is closed by then or not
    /// (`settleDrafts`).
    ///
    /// - Parameter editor: The draft's editor.
    func noteWritten(_ editor: ComposeModel) {
        for accountID in editor.accountsConcerned where accountRemovals[accountID] != nil {
            settings.namedDrafts.noteWritten(editor, of: accountID)
        }
    }

    /// The editor of a waiting message that was taken back just now, with
    /// what the core saved: nothing is read again, since the draft may go
    /// with its account before that.
    ///
    /// - Parameter taken: The saved draft.
    /// - Returns: The editor, not registered; `nil` when the draft has one or is gone by now.
    func makeEditor(of taken: TakenBack) -> ComposeModel? {
        guard compose.editors(ofDraft: taken.draftId).isEmpty, !compose.isGone(taken.draftId) else {
            return nil
        }
        let editor: ComposeModel = makeComposeModel(
            ComposeDraft(info: taken.draft), focus: .body, savedDraftID: taken.draftId)
        editor.isCancelledMessage = true
        return editor
    }

    /// Give the messages that Cancel took out of the Outbox, and that no list
    /// shows yet, an editor when their account is being removed: no dialog
    /// could name them, and they are settled as what is written meanwhile.
    /// One that was opened or changed since is a draft like any other.
    ///
    /// - Parameter accountID: The account.
    func holdTakenBack(of accountID: Int64) {
        guard accountRemovals[accountID] != nil else {
            return
        }
        for taken in takenBack.values where taken.draft.accountId == accountID && compose.timesChanged(taken.draftId) == 0 {
            makeEditor(of: taken).map(noteWritten)
        }
    }

    /// Wait until nothing is under way that may still bring a draft or a
    /// message of an account being removed: a save, a close or a send of an
    /// editor, a message being taken back, a draft being opened.
    ///
    /// - Parameter accountID: The account.
    func workFinished(of accountID: Int64) async {
        while workUnderWay.mayConcern(accountID)
            || settings.namedDrafts.written(for: accountID).contains(where: \.hasWorkUnderWay)
        {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Settle what was written for a removed account and is not settled yet,
    /// since it came after the open drafts were (`settleDrafts`).
    ///
    /// - Parameter accountID: The removed account.
    func settleWritten(ofRemoved accountID: Int64) async {
        await workFinished(of: accountID)
        while !settings.namedDrafts.written(for: accountID).isEmpty {
            await settleDrafts(ofRemoved: accountID, mailboxes: [], chosen: .delete)
        }
    }
}
