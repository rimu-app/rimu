import Foundation

/// Discarding a draft with undo and reporting failed saves: shared by the
/// quick reply and compose windows (`makeComposeModel` wires both).
extension AppModel {
    /// The undo bar's text after a draft was discarded.
    static let draftDiscardedLabel: String = "Draft discarded"

    /// Wire a compose model's discard and save-failure callbacks to the app.
    ///
    /// - Parameter model: The draft (a compose window's or a quick reply's).
    func wireDraftCallbacks(_ model: ComposeModel) {
        model.onDiscarded = { [weak self] model in
            self?.offerDiscardUndo(model)
        }
        model.onSaveFailed = { [weak self] model in
            self?.reportSaveFailure(model)
        }
    }

    /// Offer "Draft discarded" with Undo; a pending "Couldn't save the
    /// draft" toast goes with the draft.
    ///
    /// - Parameter model: The discarded draft (kept registered for the undo).
    func offerDiscardUndo(_ model: ComposeModel) {
        if errorToast == .draftNotSaved {
            clearErrorToast()
        }
        compose.track(model)
        undo.present(
            UndoOffer(kind: .draftDiscarded(draftID: model.id), label: Self.draftDiscardedLabel, accountID: model.draft.accountID))
    }

    /// A quick reply's save failed: show "Couldn't save the draft" with
    /// Retry at the bottom of the main window; the box keeps its text. A
    /// compose window shows the failure in its own bottom bar instead.
    ///
    /// A box no reader shows any more (the reader moved on while it was
    /// closing) stays with the compose center when its saved draft could
    /// not be written: opening that draft again brings the text back,
    /// and Undo of Cancel saves it before it queues anything.
    ///
    /// - Parameter model: The draft whose save failed.
    func reportSaveFailure(_ model: ComposeModel) {
        guard quickReply(composeID: model.id) != nil else {
            if compose.model(for: model.id) == nil, model.savedDraftID != nil {
                compose.keepUnsaved(model)
            }
            return
        }
        showErrorToast(.draftNotSaved) {
            await model.writeOrDrop()
        }
    }

    /// Undo a discard: the same draft comes back, saved again, in its quick
    /// reply box when that box is still under its conversation, else in a
    /// compose window.
    ///
    /// - Parameter id: The draft's compose id.
    func restoreDiscardedDraft(_ id: UUID) async {
        let quick: QuickReplyModel? = quickReply(composeID: id)
        guard let model = compose.model(for: id) ?? quick?.compose else {
            notice = "The draft is gone."
            return
        }
        await model.restoreAfterDiscard()
        if let quick {
            compose.remove(id)
            quick.open()
        } else {
            compose.requestWindow(id)
        }
    }
}
