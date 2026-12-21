import Foundation
import RimuCore

/// Saved drafts: autosave one second after the last edit, save on close,
/// explicit discard. An untouched new draft is never saved, and a saved
/// reply or forward that is untouched again is deleted on close.
extension ComposeModel {
    /// Whether there is anything worth saving: the draft changed since the
    /// window opened, or it is already a saved draft (keep it in sync).
    public var shouldSave: Bool {
        guard !isDiscarded else {
            return false
        }
        switch phase {
        case .editing:
            return savedDraftID != nil || !isUntouched
        case .sending, .sent:
            return false
        }
    }

    /// Whether this is a saved reply or forward holding nothing of the
    /// user's any more: it equals what a new box or window for it starts
    /// with (`isUntouched`: no text typed, the same recipients, From and
    /// subject, no file added). Closing deletes such a draft instead of
    /// keeping it. A new message is never one, and neither is a saved
    /// draft opened again whose fresh start is not known (`startsFresh`):
    /// equal to how it was saved, it holds what the user saved.
    public var isEmptiedAnswer: Bool {
        guard savedDraftID != nil, !isDiscarded, startsFresh, isUntouched else {
            return false
        }
        switch phase {
        case .editing:
            return draft.inReplyTo != nil || draft.forwardOf != nil || forwardOf != nil
        case .sending, .sent:
            return false
        }
    }

    /// "Saved 09:51" for the title bar, or `nil` before the first save.
    public var savedText: String? {
        lastSavedAt.map { "Saved \($0.formatted(date: .omitted, time: .shortened))" }
    }

    /// Save after the autosave delay, replacing an earlier pending autosave.
    func scheduleAutosave() {
        guard shouldSave else {
            return
        }
        autosaveTask?.cancel()
        let delay: Duration = autosaveDelay
        autosaveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            await self?.saveNow()
        }
    }

    /// Save now (off the main thread), after any save already running.
    ///
    /// - Parameter force: Save even when `shouldSave` is false (after an undone
    ///   send, whose saved draft the core deleted).
    public func saveNow(force: Bool = false) async {
        let previous: Task<Void, Never>? = saveChain
        let chain: Task<Void, Never> = Task { @MainActor [weak self] in
            await previous?.value
            await self?.performSave(force: force)
        }
        saveChain = chain
        await chain.value
    }

    /// Write the draft with `saveDraft`, keeping its id. A draft the
    /// saved draft already holds (`savedContent`) is not written again;
    /// its save error, if any, is cleared and its forward link stored,
    /// and `onDraftsChanged` is called when that link changed.
    ///
    /// - Parameter force: Save even when `shouldSave` is false.
    private func performSave(force: Bool) async {
        guard force || shouldSave, !isDiscarded else {
            return
        }
        // Nothing to write: the saved draft holds exactly this already.
        // What a save does besides writing still happens: an error from
        // a save of other text no longer applies (the text was changed
        // back to what is saved), and a forward's link whose storing
        // failed is tried again. The app hears of a link that changed,
        // since its list of drafts carries the link.
        if !force, let id = savedDraftID, savedContent == draft {
            saveError = nil
            if await storeForwardLink(draftID: id) {
                onDraftsChanged?()
            }
            return
        }
        let service: MailService = mailService
        let writing: ComposeDraft = draft
        let info: DraftInfo = writing.info()
        let id: Int64? = savedDraftID
        do {
            let saved: Int64 = try await Background.run { try service.saveDraft(draftId: id, draft: info) }
            savedDraftID = saved
            savedContent = writing
            lastSavedAt = Date()
            saveError = nil
            deletionFailed = false
            onDraftTouched?(saved)
            await storeForwardLink(draftID: saved)
            onDraftsChanged?()
        } catch {
            saveError = "Could not save the draft: \(ErrorText.describe(error))"
            onSaveFailed?(self)
        }
    }

    /// Link the saved draft to `forwardOf` in the core when the stored link
    /// differs (a new draft id, or the forward became a reply); the core
    /// keeps the link across later saves. A draft never linked stays unlinked.
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: Whether the stored link changed (set or cleared) just now.
    @discardableResult
    func storeForwardLink(draftID: Int64) async -> Bool {
        let wanted: ForwardLink = ForwardLink(draftID: draftID, messageID: forwardOf)
        let unlinkedNew: Bool = forwardOf == nil && storedForwardLink?.draftID != draftID
        guard wanted != storedForwardLink, !unlinkedNew else {
            return false
        }
        let service: MailService = mailService
        let messageID: UInt64? = forwardOf
        do {
            try await Background.run { try service.setDraftForwardOf(draftId: draftID, messageId: messageID) }
            storedForwardLink = wanted
            return true
        } catch {
            // The next save tries again; the draft itself is saved.
            return false
        }
    }

    /// Delete the saved draft (if any) and stop saving; the window (or the
    /// quick reply) then closes. The model keeps its draft, so the undo
    /// offered through `onDiscarded` can bring it back. When the saved
    /// draft cannot be deleted nothing is discarded: the editor stays as
    /// it is, with the draft's id and `saveError` saying why, and no
    /// undo is offered.
    public func discard() async {
        autosaveTask?.cancel()
        await saveChain?.value
        let wasSaved: Bool = savedDraftID != nil
        guard await deleteSavedDraft() else {
            return
        }
        isDiscarded = true
        wasSavedWhenDiscarded = wasSaved
        onDiscarded?(self)
    }

    /// Delete the saved draft, if any, in the core (which also removes the
    /// copy uploaded to the server's Drafts mailbox at the next sync).
    ///
    /// - Returns: Whether there is no saved draft any more. `false` when
    ///   the deletion failed: the id is kept, `saveError` says why and
    ///   `onSaveFailed` is called.
    private func deleteSavedDraft() async -> Bool {
        guard let id = savedDraftID else {
            return true
        }
        let service: MailService = mailService
        do {
            _ = try await Background.run { try service.deleteDraft(draftId: id) }
        } catch {
            // The saved draft still holds what it held: the editor keeps
            // its id, so nothing else takes the draft for abandoned text.
            saveError = "Could not delete the draft: \(ErrorText.describe(error))"
            deletionFailed = true
            onSaveFailed?(self)
            return false
        }
        savedDraftID = nil
        savedContent = nil
        lastSavedAt = nil
        saveError = nil
        deletionFailed = false
        onDraftTouched?(id)
        onDraftsChanged?()
        return true
    }

    /// Delete the saved draft of an emptied reply or forward, after any save
    /// already running. Unlike `discard()` the model stays in use (a quick
    /// reply's closed box) and no undo is offered: nothing of the user's is lost.
    /// A deletion that fails leaves the draft's id and says why in `saveError`.
    private func dropEmptiedAnswer() async {
        let previous: Task<Void, Never>? = saveChain
        let chain: Task<Void, Never> = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.isEmptiedAnswer else {
                return
            }
            // A failure keeps the id, so the deletion can be tried again
            // and nothing queues the old text meanwhile.
            _ = await self.deleteSavedDraft()
        }
        saveChain = chain
        await chain.value
    }

    /// Bring a discarded draft back (its undo): it is edited again and, when
    /// it had been saved or has changes, saved again as a new draft.
    public func restoreAfterDiscard() async {
        let save: Bool = wasSavedWhenDiscarded || !isUntouched
        reopenAfterUndo()
        wasSavedWhenDiscarded = false
        if save {
            await saveNow(force: true)
        }
    }

    /// Whether the editor holds something its saved draft does not.
    public var hasUnsavedEdit: Bool {
        phase == .editing && !isDiscarded && savedContent != draft
    }

    /// Hand the saved draft to a caller that queues it (Undo of Cancel):
    /// write what the editor holds, after any save already running, and
    /// stop the editor (`phase` becomes `.sending`, so it neither saves
    /// nor sends meanwhile). The caller ends the hold with
    /// `endHold(queued:)`.
    ///
    /// - Returns: Whether the editor is held with everything it has
    ///   saved. `false`, with the editor as it was, when its save failed
    ///   (`saveError` says why) or it is not being edited (it is being
    ///   sent, was sent or was discarded).
    public func holdForQueueing() async -> Bool {
        autosaveTask?.cancel()
        // An edit made while a save ran is saved in the next turn.
        for _ in 0..<3 {
            guard phase == .editing, !isDiscarded else {
                return false
            }
            if isEmptiedAnswer, hasUnsavedEdit || deletionFailed {
                // The user erased what the saved draft holds (or its
                // deletion is still owed): the saved draft is to be
                // deleted, not queued. A message that was queued with
                // nothing typed and is unchanged here is not that.
                await dropEmptiedAnswer()
                return false
            }
            await saveNow()
            guard phase == .editing, !isDiscarded, saveError == nil else {
                return false
            }
            if savedContent == draft {
                phase = .sending
                return true
            }
        }
        return false
    }

    /// End a hold taken with `holdForQueueing()`.
    ///
    /// - Parameter outboxID: The message the saved draft became: the
    ///   editor is done (`phase` becomes `.sent`, which closes a window
    ///   and a quick reply's box) and holds no saved draft any more.
    ///   `nil` when nothing was queued: the editor is edited again.
    public func endHold(queued outboxID: Int64?) {
        guard let outboxID else {
            phase = .editing
            return
        }
        savedDraftID = nil
        savedContent = nil
        lastSavedAt = nil
        phase = .sent(outboxID: outboxID)
    }

    /// Called when the window (or a quick reply's box) closed: save a draft
    /// worth keeping; delete the saved draft of a reply or forward that
    /// holds nothing of the user's any more (`isEmptiedAnswer`).
    public func windowDidClose() async {
        autosaveTask?.cancel()
        await writeOrDrop()
    }

    /// Write what the editor holds, as a close does: an emptied reply or
    /// forward loses its saved draft, anything else worth keeping is saved.
    public func writeOrDrop() async {
        if isEmptiedAnswer {
            await dropEmptiedAnswer()
        } else if shouldSave {
            await saveNow()
        }
    }

    /// Close an editor nothing shows any more (a quick reply whose reader
    /// moved on or closed): `windowDidClose` runs in a task of its own,
    /// which `closeFinished()` waits for.
    public func beginClose() {
        let previous: Task<Void, Never>? = closing
        closing = Task { @MainActor in
            await previous?.value
            await self.windowDidClose()
        }
    }

    /// Wait for the close begun with `beginClose()`, if one is running.
    public func closeFinished() async {
        await closing?.value
    }
}
