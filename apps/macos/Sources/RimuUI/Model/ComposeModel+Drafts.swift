import Foundation
import RimuCore

/// Saved drafts: autosave one second after the last edit, save on close,
/// explicit discard. An untouched new draft is never saved, and a saved
/// reply or forward that is untouched again is deleted on close.
extension ComposeModel {
    /// Whether there is anything worth saving: the draft changed since the
    /// window opened, or it is already a saved draft (keep it in sync). Not
    /// one without an account that the user emptied.
    public var shouldSave: Bool {
        guard !isDiscarded, !isSample else {
            return false
        }
        switch phase {
        case .editing:
            return savedDraftID != nil || !(isUntouched || isEmptiedWithoutAccount)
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
    ///   discard, whose saved draft is deleted) or the draft holds the text.
    public func saveNow(force: Bool = false) async {
        beginWork(.saving)
        defer { endWork(.saving) }
        let previous: Task<Void, Never>? = saveChain
        let chain: Task<Void, Never> = Task { @MainActor [weak self] in
            await previous?.value
            await self?.performSave(force: force)
        }
        saveChain = chain
        await chain.value
    }

    /// Write the draft with `saveDraft`, keeping its id. One that has no
    /// account is kept without one, and `saveError` is about that. A draft the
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
        let id: Int64? = savedDraftID ?? keptID
        // An emptied reply written over a saved draft that held more.
        let erasing: Bool = isEmptiedAnswer && savedContent != writing
        let emptied: Bool = isEmptiedAnswer
        // Not so for an untouched draft whose discard was undone.
        let wasWorthSaving: Bool = shouldSave
        savingInAccount = writing.accountID
        writesUnderWay += 1
        defer {
            savingInAccount = nil
            writesUnderWay -= 1
        }
        onWorkBegun?(self)
        do {
            let saved: Int64 = try await Background.run { try service.saveDraft(draftId: id, draft: info) }
            // Asked before the draft has its id: with one, any draft is worth saving.
            let isEmptiedSince: Bool = wasWorthSaving && isEditing && !shouldSave
            letGoOfKept()
            savedDraftID = saved
            wasEmptiedInSave = isEmptiedSince || isEmptiedInSave
            if phase == .sending || isDiscarding {
                // The send or discard this save ran into owns the draft
                // from the moment the draft has an id.
                _ = ownDraft()
            }
            savedContent = writing
            lastSavedAt = Date()
            saveError = nil
            deletionFailed = false
            failedDiscardOf = nil
            savedErasure = erasing || (savedErasure && emptied)
            onDraftTouched?(saved)
            await storeForwardLink(draftID: saved)
            onDraftsChanged?()
        } catch {
            let isWithoutAccount: Bool = hasNoAccount(writing)
            if keptID != nil || isWithoutAccount {
                // No account has it: what is new in it is kept without one.
                let failure: Error? = await storeWithoutAccount()
                if isWithoutAccount {
                    // Nobody chose an account, so that is all there is to save.
                    noteKept(failure)
                    return
                }
            }
            saveError = Self.saveFailed + ErrorText.describe(error)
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
        // One at a time, and not while the draft is being sent or is
        // owned by another operation (Undo of Cancel).
        guard phase == .editing, !isDiscarding, !isDiscarded, ownDraft() else {
            return
        }
        isDiscarding = true
        beginWork(.saving)
        defer {
            isDiscarding = false
            disownDraft()
            endWork(.saving)
        }
        autosaveTask?.cancel()
        await saveChain?.value
        guard phase == .editing, ownDraft() else {
            return
        }
        let wasSaved: Bool = savedDraftID != nil
        // Set before the attempt: whoever hears of the failure sees that
        // it was a discard that failed. A deletion that works clears it.
        failedDiscardOf = draft
        discardAttempt += 1
        guard await deleteSavedDraft() else {
            return
        }
        failedDiscardOf = nil
        isDiscarded = true
        wasSavedWhenDiscarded = wasSaved
        onDiscarded?(self)
    }

    /// Delete the saved draft, if any, in the core (which also removes the
    /// copy uploaded to the server's Drafts mailbox at the next sync), or the
    /// one it keeps without an account.
    ///
    /// - Returns: Whether there is no saved draft any more. `false` when
    ///   the deletion failed: the id is kept, `saveError` says why and
    ///   `onSaveFailed` is called.
    private func deleteSavedDraft() async -> Bool {
        guard let id = savedDraftID ?? keptID else {
            return true
        }
        let service: MailService = mailService
        do {
            _ = try await Background.run { try service.deleteDraft(draftId: id) }
        } catch {
            // The saved draft still holds what it held: the editor keeps
            // its id, so nothing else takes the draft for abandoned text.
            saveError = "Could not delete the draft: \(ErrorText.describe(error))"
            // Not for a Trash that was given up while it ran: the draft is kept.
            deletionFailed = !isDiscarding || failedDiscardOf != nil
            onSaveFailed?(self)
            return false
        }
        letGoOfKept()
        savedDraftID = nil
        savedContent = nil
        lastSavedAt = nil
        saveError = nil
        deletionFailed = false
        failedDiscardOf = nil
        savedErasure = false
        wasEmptiedInSave = false
        onDraftTouched?(id)
        onDraftGone?(id)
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
            guard let self, self.owesDeletion else {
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

    /// Edit a message again that was taken back out of the Outbox, where the
    /// core made it a saved draft. That draft is this editor's from here on,
    /// also when the save that follows fails or never comes.
    /// The editor's own text is written over it: the core read the draft from
    /// the message, where a picture may be a smaller copy.
    ///
    /// - Parameter draftID: The saved draft.
    func goOn(asDraft draftID: Int64) async {
        reopenAfterUndo()
        // The user sent it as it is: it stays, however little it holds.
        wasEmptiedInSave = false
        savedDraftID = draftID
        savedContent = nil
        lastSavedAt = Date()
        onDraftTouched?(draftID)
        onDraftsChanged?()
        await saveNow(force: true)
    }

    /// Whether the user emptied a draft that has no account and that the core keeps.
    var isEmptiedKept: Bool {
        keptID != nil && !shouldSave && phase == .editing && !isDiscarded
    }

    /// Whether the user emptied this saved reply or forward, so that its
    /// saved draft is to be deleted: an emptied answer (`isEmptiedAnswer`)
    /// whose erasure is in the editor only, or is saved already
    /// (`savedErasure`), or whose deletion failed before. A message
    /// taken back out of the Outbox (`isCancelledMessage`) that is none
    /// of these was queued with nothing typed and stays a draft. Any
    /// other emptied answer is deleted, as it holds nothing of the user's.
    public var isErasedAnswer: Bool {
        isEmptiedAnswer && (!isCancelledMessage || hasUnsavedEdit || savedErasure || deletionFailed)
    }

    /// Whether the user emptied the draft while the save that made its saved
    /// draft was still running, and wrote nothing in it since. A new message
    /// emptied after it was saved is not one: it stays a draft.
    var isEmptiedInSave: Bool {
        wasEmptiedInSave && savedDraftID != nil && isEditing && (isUntouched || draft.holdsNothing)
    }

    /// Whether the user emptied a draft that is still stored, in its account
    /// (`isErasedAnswer`, `isEmptiedInSave`) or without one (`isEmptiedKept`):
    /// a close and a quit delete it, and neither is done before that worked.
    var owesDeletion: Bool {
        isErasedAnswer || isEmptiedKept || isEmptiedInSave
    }

    /// Whether Trash failed on exactly what the editor still holds, so
    /// that trying again means discarding, not saving.
    public var owesDiscard: Bool {
        failedDiscardOf == draft && savedDraftID != nil && !isDiscarded && phase == .editing
    }

    /// Take the saved draft, if there is one, for this editor's send or
    /// discard. Safe to call again once the draft has an id.
    ///
    /// - Returns: `false` when another operation owns the draft.
    func ownDraft() -> Bool {
        guard let id = savedDraftID else {
            return true
        }
        if let owned = ownedDraft, owned.id == id {
            return true
        }
        guard let takeDraft else {
            ownedDraft = (id, nil)
            return true
        }
        guard let token = takeDraft(id) else {
            return false
        }
        ownedDraft = (id, token)
        return true
    }

    /// Give back the saved draft taken with `ownDraft()`, if any.
    func disownDraft() {
        if let owned = ownedDraft, let token = owned.token {
            giveDraftBack?(owned.id, token)
        }
        ownedDraft = nil
    }

    /// Whether the editor holds something its saved draft does not.
    public var hasUnsavedEdit: Bool {
        phase == .editing && !isDiscarded && savedContent != draft
    }

    /// What became of a hold asked for by Undo of Cancel.
    enum QueueingHold: Equatable {
        /// The editor is held, with everything it has saved.
        case held
        /// Its save failed, or the deletion of an emptied reply's draft, for this reason.
        case notSaved(String)
        /// A file, an image or a template is still being added.
        case stillAdding
        /// One could not be added meanwhile.
        case notAdded
        /// It is not being edited: it is being sent, was sent or
        /// discarded, or was an emptied reply whose draft is deleted now.
        case notEdited
    }

    /// Hand the saved draft to a caller that queues it (Undo of Cancel):
    /// write what the editor holds, after any save already running, and
    /// stop the editor (`phase` becomes `.sending`, so it neither saves
    /// nor sends meanwhile). The caller ends the hold with
    /// `endHold(queued:)`.
    ///
    /// - Returns: Whether the editor is held with everything it has
    ///   saved; if not it is as it was, and the result says why.
    func holdForQueueing() async -> QueueingHold {
        let failures: Int = failedAdditions
        autosaveTask?.cancel()
        // An edit made while a save ran is saved in the next turn.
        for _ in 0..<3 {
            switch await additionsEnded(since: failures) {
            case .ended:
                break
            case .stillAdding:
                return .stillAdding
            case .failed:
                return .notAdded
            }
            guard phase == .editing, !isDiscarded else {
                return .notEdited
            }
            if isErasedAnswer {
                // The user erased the reply: the saved draft is to be
                // deleted, not queued. A message that was queued with
                // nothing typed and is unchanged here is not that.
                await dropEmptiedAnswer()
                return saveError.map(QueueingHold.notSaved) ?? .notEdited
            }
            await saveNow()
            guard phase == .editing, !isDiscarded else {
                return .notEdited
            }
            if let saveError {
                return .notSaved(saveError)
            }
            if savedContent == draft, !isAdding, failedAdditions == failures {
                phase = .sending
                handOff()
                return .held
            }
        }
        return isAdding ? .stillAdding : .notEdited
    }

    /// End a hold taken with `holdForQueueing()`.
    ///
    /// - Parameter outboxID: The message the saved draft became: the
    ///   editor is done (`phase` becomes `.sent`, which closes a window
    ///   and a quick reply's box) and holds no saved draft any more.
    ///   `nil` when nothing was queued: the editor is edited again.
    public func endHold(queued outboxID: Int64?) {
        guard let outboxID else {
            editAgain()
            return
        }
        savedDraftID = nil
        savedContent = nil
        lastSavedAt = nil
        phase = .sent(outboxID: outboxID)
        takeBack()
    }

    /// Called when the window (or a quick reply's box) closed: save a draft
    /// worth keeping; delete the saved draft of a reply or forward that
    /// holds nothing of the user's any more (`isEmptiedAnswer`).
    public func windowDidClose() async {
        autosaveTask?.cancel()
        await writeOrDrop()
    }

    /// Write what the editor holds, as a close does: a reply or forward
    /// the user emptied (`isErasedAnswer`) loses its saved draft, a draft
    /// without an account they emptied the one the core keeps, and
    /// anything else worth keeping is saved. A save that is running comes
    /// first, as the draft may get its id from it, and what the user
    /// emptied while this one ran is deleted after it.
    public func writeOrDrop() async {
        await saveFinished()
        if !owesDeletion, shouldSave {
            await saveNow()
        }
        if owesDeletion {
            await dropEmptiedAnswer()
        }
    }

    /// What `saveError` begins with for a save that failed; the reason follows.
    static let saveFailed: String = "Could not save the draft: "

    /// Why the draft was not saved for a quit: what the save said and what
    /// could not be added to it, else what is not over yet.
    ///
    /// - Parameter failures: `failedAdditions` when the app was asked to
    ///   quit: the user saw those before that.
    /// - Returns: The reason, as sentences; one line for each.
    func unsavedReason(since failures: Int) -> String {
        let notSaved: String? = saveError.map { error in
            error.hasPrefix(Self.saveFailed) ? String(error.dropFirst(Self.saveFailed.count)) : error
        }
        let notAdded: [String] = failureText(since: failures)?.split(separator: "\n").map(String.init) ?? []
        let reasons: [String] = [notSaved].compactMap { $0 } + notAdded
        if !reasons.isEmpty {
            return reasons.map(UnsavedReason.text).joined(separator: "\n")
        }
        return isAdding ? UnsavedReason.text(Self.stillAdding) : UnsavedReason.tooSlow
    }

    /// Whether the editor holds something of the user's that is saved
    /// nowhere yet, also a file, an image or a template still being added to
    /// an empty draft, or a message not yet handed to the Outbox. Not a reply the user emptied or a draft they threw
    /// away, also when the saved draft could not be deleted: nothing of
    /// theirs is lost with it (`isUnsettled` counts the emptied one).
    var holdsUnsaved: Bool {
        guard !isDiscarded else {
            return false
        }
        switch phase {
        case .editing:
            return isAdding || (shouldSave && hasUnsavedEdit && !owesDeletion && !owesDiscard)
        case .sending:
            return true
        case .sent:
            return false
        }
    }

    /// Whether the store does not have what the editor holds: something of
    /// the user's is saved nowhere (`holdsUnsaved`), or a draft they emptied
    /// is still there (`owesDeletion`) or is being written right now, which
    /// would bring back the text they deleted. Not a draft without an
    /// account that the core keeps.
    var isUnsettled: Bool {
        owesDeletion || (writesUnderWay > 0 && isEditing && !shouldSave) || (holdsUnsaved && !isKeptWithoutAccount)
    }

    /// Write what the editor holds before the app quits, after a close or a
    /// send already under way. What is typed meanwhile is written too, and
    /// what is still being added, once it is there.
    ///
    /// - Parameters:
    ///   - end: When to give up; a save that runs is not broken off.
    ///   - begun: `failedAdditions` when the app was asked to quit.
    /// - Returns: How it ended: failed too when the stored draft of an
    ///   emptied one could not be deleted, or something could not be
    ///   added since then, which the user has not decided about (`saveError`
    ///   or `attachmentNotice` says why).
    func saveForQuit(until end: ContinuousClock.Instant, failures begun: Int) async -> QuitPreparation.DraftOutcome {
        await closeFinished()
        var failures: Int = begun
        var isIncomplete: Bool = false
        while true {
            while phase == .sending {
                guard ContinuousClock.now < end else {
                    return .timedOut
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            // What is there is saved first: the rest may not come.
            await writeOrDrop()
            switch await additionsEnded(since: failures, until: end) {
            case .ended:
                break
            case .stillAdding:
                return isIncomplete ? .failed : .timedOut
            case .failed:
                // The other files are still waited for and saved.
                failures = failedAdditions
                isIncomplete = true
                continue
            }
            if !isUnsettled {
                return isIncomplete ? .failed : .saved
            }
            if saveError != nil {
                return .failed
            }
            guard ContinuousClock.now < end else {
                return .timedOut
            }
        }
    }

    /// Close an editor nothing shows any more (a quick reply whose reader
    /// moved on or closed): `windowDidClose` runs in a task of its own,
    /// which `closeFinished()` waits for.
    public func beginClose() {
        noteLeft()
        failuresWhenLeft = failedAdditions
        beginWork(.saving)
        let previous: Task<Void, Never>? = closing
        closing = Task { @MainActor in
            await previous?.value
            await self.windowDidClose()
            self.onClosed?(self)
            self.endWork(.saving)
        }
    }

    /// Tell the app that the editor left the screen (`onLeft`).
    /// Leaving keeps the draft, so a Trash that failed before is over.
    public func noteLeft() {
        endDiscardAttempt()
        onLeft?(self)
    }

    /// Give up a Trash that failed: the draft is kept, so a later failure
    /// is that of a save, and the old Retry does nothing.
    private func endDiscardAttempt() {
        discardAttempt += 1
        if failedDiscardOf != nil {
            failedDiscardOf = nil
            deletionFailed = false
        }
    }

    /// Wait for the saves begun so far, if one is running.
    public func saveFinished() async {
        await saveChain?.value
    }

    /// Wait for the close begun with `beginClose()`, if one is running.
    public func closeFinished() async {
        await closing?.value
    }
}
