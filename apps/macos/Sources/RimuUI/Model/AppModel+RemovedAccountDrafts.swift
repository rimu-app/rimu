import Foundation
import RimuCore

/// What becomes of drafts that are open while their account is removed. The
/// core keeps them without an account from the step that deletes it
/// (`AppModel+LeftDrafts.swift`); what is open is the user's to
/// decide about first, and nothing gets another account without that.
extension AppModel {
    /// What the Remove dialog asks about an account now.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The account, its open drafts and those an earlier dialog
    ///   named that are left, and the account that may keep them: the one new
    ///   mail is sent from, else the first other one.
    func removalRequest(for accountID: Int64) -> RemovalRequest {
        let others: [AccountInfo] = sidebar.accounts.filter { $0.id != accountID && accountRemovals[$0.id] == nil }
        let keeper: AccountInfo? = others.first { $0.id == general.newMailAccountID } ?? others.first
        let editors: [ComposeModel] =
            openDrafts.filter(isOpenDraft) + settings.namedDrafts.named(for: accountID).filter(isDraftLeft)
        return RemovalRequest(
            accountID: accountID,
            drafts: compose.inOrderMade(editors)
                .filter { $0.draft.accountID == accountID }
                .map { RemovalRequest.Draft(id: $0.id, subject: $0.draft.subject) },
            keeper: keeper.map { RemovalRequest.Keeper(accountID: $0.id, name: AccountText.name(of: $0)) })
    }

    /// Whether an editor holds a draft the user has open: with something in
    /// it, saved or not. A quick reply's closed box that is saved is a saved
    /// draft like any other.
    ///
    /// - Parameter editor: The editor.
    /// - Returns: `true` for one a removal asks about.
    func isOpenDraft(_ editor: ComposeModel) -> Bool {
        guard editor.isWorthKeeping else {
            return false
        }
        let isClosedBox: Bool = quickReply(composeID: editor.id).map { !$0.isOpen } ?? false
        return !isClosedBox || editor.hasUnsavedEdit || editor.isAdding
    }

    /// Wait until the messages just sent from an account are in the Outbox,
    /// or are edited again because that failed, for a moment at most.
    ///
    /// - Parameter accountID: The account.
    func sendsStarted(from accountID: Int64) async {
        let end: ContinuousClock.Instant = .now + .seconds(3)
        while openDrafts.contains(where: { $0.draft.accountID == accountID && $0.phase == .sending }), .now < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Carry out what the user chose for the open drafts of an account that
    /// is removed now. A named draft goes, or becomes a new draft of the
    /// other account and is saved there, in the version its last editor has,
    /// also when that has closed. One the user gave another account since is
    /// that account's. One that was not named (opened or written while the
    /// account was being removed), or that was sent after the answer, stays
    /// as it is, without an account until
    /// the user chooses one in its From field; when it was closed by then its
    /// window opens again. A quick reply
    /// that stays after its conversation went moves to a compose window; one
    /// of another account is saved there as a draft. An editor with nothing
    /// in it closes. Drafts of other accounts that answer a deleted message
    /// no longer name it. What is under way is waited for first.
    ///
    /// - Parameters:
    ///   - accountID: The removed account.
    ///   - mailboxes: The mailboxes it had.
    ///   - chosen: The user's choice for the drafts the dialog named.
    func settleDrafts(ofRemoved accountID: Int64, mailboxes: Set<Int64>, chosen: RemovedDrafts) async {
        await workFinished(of: accountID)
        let open: [ComposeModel] = openDrafts
        let written: [ComposeModel] = settings.namedDrafts.written(for: accountID)
        for editor in settings.namedDrafts.answered(for: accountID) + written
        where (editor.draft.accountID == accountID || editor.isStored(inAccount: accountID)) && isDraftLeft(editor)
            && !open.contains(where: { $0 === editor })
        {
            // Closed: whoever opens the draft from here on gets this editor.
            compose.keepUnsaved(editor)
        }
        for editor in compose.inOrderMade(openDrafts) where !editor.isDiscarded {
            await settle(editor, ofRemoved: accountID, mailboxes: mailboxes, chosen: chosen)
        }
        settings.namedDrafts.settled(written, of: accountID)
    }

    /// Take in the messages that were in the Outbox of an account when the
    /// core removed it. One that was not handed to the server is a draft
    /// again, in the editor it was sent from while there is one, and is
    /// settled as a draft written during the removal (`settleDrafts`). One
    /// the server may have does not come back, as that would read as unsent:
    /// the Activity log says so.
    ///
    /// - Parameters:
    ///   - removed: What the core deleted.
    ///   - account: The account.
    func takeIn(_ removed: RemovedAccount, of account: AccountInfo) async {
        // An editor that has not heard yet that its message was queued is that message's.
        await workFinished(of: account.id)
        for message in removed.unsent {
            let sender: ComposeModel? = compose.editor(sentAs: message.outboxId)
            let editor: ComposeModel = sender ?? makeComposeModel(ComposeDraft(info: message.draft), focus: .body)
            editor.returnUnsent()
            // The editor it was sent from has more than the message, as a picture before it was made smaller.
            editor.takeKept(message.draftId, holding: sender == nil ? editor.draft : nil)
            readerWithBox(of: editor)?.quickReply = nil
            compose.keepUnsaved(editor)
            noteWritten(editor)
        }
        forgetTooLate(for: removed.unsent.map(\.outboxId))
        let gone: Set<Int64> = Set(removed.unsent.map(\.outboxId) + removed.undelivered.map(\.outboxId))
        undo.forget { $0.outboxID.map(gone.contains) ?? false }
        if !removed.undelivered.isEmpty {
            activity.record(
                ActivityEvents.undelivered(
                    removed.undelivered, accountName: AccountText.name(of: account), now: Date()))
        }
    }

    /// Settle one open draft (`settleDrafts`). What has to be waited for
    /// comes first; from there to the draft's new account nothing is waited
    /// for, so the account the user chose last is the one that counts, also
    /// one chosen during the wait. One chosen while the draft is
    /// saved after that is saved as any change is.
    ///
    /// - Parameters:
    ///   - editor: The draft's editor.
    ///   - accountID: The removed account.
    ///   - mailboxes: The mailboxes it had.
    ///   - chosen: The user's choice for the drafts the dialog named.
    private func settle(
        _ editor: ComposeModel, ofRemoved accountID: Int64, mailboxes: Set<Int64>, chosen: RemovedDrafts
    ) async {
        let deleted: Set<UInt64> = await deletedMessages(of: editor)
        await editor.workFinished()
        guard !editor.isDiscarded else {
            return
        }
        let reader: ReaderModel? = readerWithBox(of: editor)
        let losesConversation: Bool = reader?.state.row?.mailboxId.map(mailboxes.contains) == true
        switch editor.phase {
        case .editing:
            break
        case .sending, .sent:
            if losesConversation {
                editor.abandon()
                reader?.quickReply = nil
            }
            return
        }
        let isOfRemoved: Bool = editor.draft.accountID == accountID
        let hadSavedDraft: Bool = editor.savedDraftID != nil
        noteDeletedRow(of: editor, ofRemoved: accountID)
        let box: QuickReplyModel? = reader?.quickReply
        let isRegistered: Bool = compose.model(for: editor.id) != nil
        let isShown: Bool = (isRegistered && !compose.isKept(editor.id)) || box?.isOpen == true
        var destination: Int64?
        if isOfRemoved {
            let isNamed: Bool = settings.namedDrafts.answered(for: accountID).contains { $0 === editor }
            let isWritten: Bool = settings.namedDrafts.written(for: accountID).contains { $0 === editor }
            let isOpen: Bool = (isRegistered || box != nil) && isOpenDraft(editor)
            let stays: Bool = isOpen || ((isNamed || isWritten) && editor.isWorthKeeping)
            guard stays, !(isNamed && chosen == .delete) else {
                reader?.quickReply = nil
                compose.remove(editor.id)
                await abandon(editor, ofRemoved: accountID)
                return
            }
            destination = isNamed ? keeper(chosen, afterRemoving: accountID) : nil
        }
        editor.leaveRemovedAccount(
            accountID, for: sidebar.accounts.filter { $0.id != accountID }, withoutMessages: deleted, movingTo: destination,
            keptAs: leftDraft(of: editor, ofRemoved: accountID))
        if isOfRemoved, losesConversation || (destination == nil && !isShown) {
            showInWindow(editor)
        }
        if isOfRemoved, destination == nil {
            // What was typed since the core kept it, or all of it.
            await editor.keepWithoutAccount()
        }
        // Also one given another account, but not saved there before the old one went.
        if destination != nil || (!isOfRemoved && hadSavedDraft && editor.savedDraftID == nil) {
            await editor.saveNow(force: true)
            compose.forgetIfSettled(editor.id)
        }
        if !isOfRemoved, losesConversation {
            reader?.quickReply = nil
            await editor.windowDidClose()
            if editor.saveError != nil {
                compose.keepUnsaved(editor)
            }
        }
        if editor.saveError != nil, editor.savedDraftID == nil,
            compose.isKept(editor.id) || (compose.model(for: editor.id) == nil && readerWithBox(of: editor) == nil)
        {
            // Saved nowhere now, whoever chose its account: its window says why.
            showInWindow(editor)
        }
    }

    /// The account that gets a named draft by the user's choice.
    ///
    /// - Parameters:
    ///   - chosen: The choice.
    ///   - accountID: The removed account.
    /// - Returns: The account; `nil` for none, also when that account is
    ///   going too by now: then the draft stays without one.
    private func keeper(_ chosen: RemovedDrafts, afterRemoving accountID: Int64) -> Int64? {
        switch chosen {
        case .delete:
            return nil
        case .move(let keeper):
            let isThere: Bool = keeper != accountID && sidebar.accounts.contains { $0.id == keeper }
            return isThere && accountRemovals[keeper] == nil ? keeper : nil
        }
    }

    /// Note that the saved draft of an editor went with the account, when it
    /// was that account's in the store: nothing opens or lists it any more.
    ///
    /// - Parameters:
    ///   - editor: The draft's editor.
    ///   - accountID: The removed account.
    private func noteDeletedRow(of editor: ComposeModel, ofRemoved accountID: Int64) {
        if let id = editor.savedDraftID, editor.isStored(inAccount: accountID) {
            compose.noteChanged(id)
            draftGone(id)
        }
    }

    /// The reader that has an editor's quick reply.
    ///
    /// - Parameter editor: The editor.
    /// - Returns: The reader; `nil` for a compose window's editor.
    private func readerWithBox(of editor: ComposeModel) -> ReaderModel? {
        ([reader] + conversationTabs.map(\.reader)).first { $0.quickReply?.compose === editor }
    }

    /// The messages a draft answers or forwards that are gone.
    ///
    /// - Parameter editor: The draft's editor.
    /// - Returns: Their ids; one that cannot be looked up counts as there.
    private func deletedMessages(of editor: ComposeModel) async -> Set<UInt64> {
        let service: MailService = self.service
        let linked: Set<UInt64> = Set([editor.draft.inReplyTo, editor.draft.forwardOf, editor.forwardOf].compactMap { $0 })
        let gone: Set<UInt64>? = try? await Background.run {
            try linked.filter { try service.messageRow(messageId: $0) == nil }
        }
        return gone ?? []
    }
}

extension ComposeModel {
    /// Whether the editor holds something of the user's, saved or not, or
    /// something is still being added to it. Not a reply the user emptied or
    /// a draft they threw away.
    var isWorthKeeping: Bool {
        guard phase == .editing, !isDiscarded else {
            return false
        }
        return isAdding || (shouldSave && !isErasedAnswer && !owesDiscard)
    }

    /// Whether the saved draft is one of an account in the store, whatever
    /// account the editor has by now.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `false` without a saved draft.
    func isStored(inAccount accountID: Int64) -> Bool {
        savedDraftID != nil && (savedContent ?? draft).accountID == accountID
    }

    /// Stop writing this draft anywhere and close its window: the account it
    /// belongs to is gone. No undo is offered.
    func abandon() {
        autosaveTask?.cancel()
        isDiscarded = true
    }

    /// Edit a message again that was queued and not sent: all of it counts
    /// as the user's and as unsaved.
    func returnUnsent() {
        reopenAfterUndo()
        isCancelledMessage = true
        countAsWritten()
    }

    /// Go on without a removed account: links to deleted messages go. A
    /// draft stored in it has no saved draft any more, so all of its text
    /// counts as unsaved, also in one opened and not changed. A draft of it becomes
    /// one of another account, with that account's signature in place of an
    /// untouched one, only when that account is given.
    ///
    /// - Parameters:
    ///   - removed: The removed account.
    ///   - accounts: The accounts left.
    ///   - deleted: The messages deleted with the account.
    ///   - destination: The account the user chose for a draft of the removed one.
    ///   - kept: The id under which the core keeps its saved draft without an account, if it does.
    func leaveRemovedAccount(
        _ removed: Int64, for accounts: [AccountInfo], withoutMessages deleted: Set<UInt64>,
        movingTo destination: Int64? = nil, keptAs kept: Int64? = nil
    ) {
        let wasUntouched: Bool = isUntouched
        let isOfRemoved: Bool = draft.accountID == removed
        let hasLostRow: Bool = isStored(inAccount: removed)
        if let message = forwardOf, deleted.contains(message) {
            forwardOf = nil
        }
        if let message = draft.forwardOf, deleted.contains(message) {
            draft.forwardOf = nil
        }
        if let message = draft.inReplyTo, deleted.contains(message) {
            draft.inReplyTo = nil
        }
        if let destination {
            // The old account's signature is found, and replaced, while that account is still known.
            self.accounts = self.accounts.filter { $0.id == removed } + accounts
            setAccount(destination)
        }
        self.accounts = accounts
        if !isOfRemoved, wasUntouched {
            // Still untouched; a saved draft that was opened keeps counting as one with the user's text.
            initialDraft = draft
        }
        guard hasLostRow || (isOfRemoved && savedDraftID == nil) else {
            return
        }
        if hasLostRow, wasUntouched, !startsFresh || isCancelledMessage {
            countAsWritten()
        }
        if let kept {
            takeKept(kept, holding: savedContent)
        }
        savedDraftID = nil
        savedContent = nil
        lastSavedAt = nil
        saveError = nil
        // A send that failed did so since the account was going.
        sendError = nil
        storedForwardLink = nil
    }
}
