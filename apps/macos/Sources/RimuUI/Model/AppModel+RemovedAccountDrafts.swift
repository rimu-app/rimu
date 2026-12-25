import Foundation
import RimuCore

/// What becomes of drafts that are open while their account is removed. The
/// saved ones go with the account in the core; what is open is the user's to
/// decide about first, and nothing gets another account without that.
extension AppModel {
    /// What the Remove dialog asks about an account now.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - held: The editors of the drafts an earlier dialog named; one
    ///     that has closed is named again while its draft is saved.
    /// - Returns: The account, its open drafts, and the account that may
    ///   keep them: the one new mail is sent from, else the first other one.
    func removalRequest(for accountID: Int64, named held: [ComposeModel] = []) -> RemovalRequest {
        let others: [AccountInfo] = sidebar.accounts.filter { $0.id != accountID && accountRemovals[$0.id] == nil }
        let keeper: AccountInfo? = others.first { $0.id == general.newMailAccountID } ?? others.first
        return RemovalRequest(
            accountID: accountID,
            drafts: draftEditors(with: held)
                .filter { editor in
                    editor.draft.accountID == accountID
                        && (isStillOpen(editor) || (held.contains { $0 === editor } && isClosedDraft(editor)))
                }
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
    /// other account and is saved there, also when its editor closed while
    /// the account was being removed. One that was not named (opened
    /// while the account was being removed) stays open as it is, without an
    /// account until the user chooses one in its From field. A quick reply
    /// that stays after its conversation went moves to a compose window; one
    /// of another account is saved there as a draft. An editor with nothing
    /// in it closes. Drafts of other accounts that answer a deleted message
    /// no longer name it.
    ///
    /// - Parameters:
    ///   - accountID: The removed account.
    ///   - mailboxes: The mailboxes it had.
    ///   - chosen: The user's choice.
    ///   - held: The editors of the drafts that were named.
    func settleDrafts(
        ofRemoved accountID: Int64, mailboxes: Set<Int64>, chosen: RemovedDrafts, held: [ComposeModel] = []
    ) async {
        let accounts: [AccountInfo] = sidebar.accounts.filter { $0.id != accountID }
        let (editors, chosen): ([ComposeModel], RemovedDrafts) = settledEditors(chosen, held: held)
        for editor in editors where !editor.isDiscarded {
            await editor.closeFinished()
            await editor.saveFinished()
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
                continue
            }
            if editor.draft.accountID == accountID {
                await settle(editor, ofRemoved: accountID, for: accounts, losesConversation: losesConversation, chosen: chosen)
                continue
            }
            editor.leaveRemovedAccount(accountID, for: accounts, withoutMessages: await deletedMessages(of: editor))
            if losesConversation {
                reader?.quickReply = nil
                await editor.windowDidClose()
                if editor.saveError != nil {
                    compose.keepUnsaved(editor)
                }
            }
        }
    }

    /// The editors a removal settles: those of the open drafts and, of the
    /// named ones that have closed, those whose draft was still there. A
    /// draft to keep that was opened in another editor since is kept there.
    ///
    /// - Parameters:
    ///   - chosen: The user's choice.
    ///   - held: The editors of the drafts that were named.
    /// - Returns: The editors, and the choice with those other editors in it.
    private func settledEditors(_ chosen: RemovedDrafts, held: [ComposeModel]) -> ([ComposeModel], RemovedDrafts) {
        let others: [UUID] = held.filter { !isStillOpen($0) }.compactMap { editor in
            editor.savedDraftID.flatMap { self.editor(ofDraft: $0) }?.id
        }
        let open: [ComposeModel] = openDrafts
        let closed: [ComposeModel] = held.filter { editor in
            !open.contains { $0 === editor } && isClosedDraft(editor)
        }
        closed.forEach(compose.keepUnsaved)
        switch chosen {
        case .delete(let named):
            return (draftEditors(with: closed), .delete(named))
        case .move(let named, let keeper):
            return (draftEditors(with: closed), .move(named.union(others), to: keeper))
        }
    }

    /// Carry out the choice for one open draft of the removed account (`settleDrafts`).
    ///
    /// - Parameters:
    ///   - editor: The draft's editor.
    ///   - accountID: The removed account.
    ///   - accounts: The accounts left.
    ///   - losesConversation: Whether it is a quick reply to a conversation that went.
    ///   - chosen: The user's choice.
    private func settle(
        _ editor: ComposeModel, ofRemoved accountID: Int64, for accounts: [AccountInfo], losesConversation: Bool,
        chosen: RemovedDrafts
    ) async {
        var stays: Bool = isOpenDraft(editor)
        if let id = editor.savedDraftID {
            draftGone(id)
        }
        let goes: Bool
        var destination: Int64?
        switch chosen {
        case .delete(let named):
            goes = named.contains(editor.id)
        case .move(let named, let keeper):
            goes = false
            // A quick reply's box may have been closed since it was named.
            stays = stays || (named.contains(editor.id) && editor.isWorthKeeping)
            // The other account may be going too by now: then the draft stays without one.
            if named.contains(editor.id), accountRemovals[keeper] == nil, accounts.contains(where: { $0.id == keeper }) {
                destination = keeper
            }
        }
        guard stays, !goes else {
            editor.abandon()
            readerWithBox(of: editor)?.quickReply = nil
            compose.remove(editor.id)
            return
        }
        editor.leaveRemovedAccount(
            accountID, for: accounts, withoutMessages: await deletedMessages(of: editor), movingTo: destination)
        if losesConversation || (destination == nil && compose.isKept(editor.id)) {
            showInWindow(editor)
        }
        if destination != nil {
            await editor.saveNow(force: true)
            compose.forgetIfSettled(editor.id)
            if compose.isKept(editor.id), editor.saveError != nil {
                // Saved nowhere now: its window says why.
                showInWindow(editor)
            }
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

    /// Stop writing this draft anywhere and close its window: the account it
    /// belongs to is gone. No undo is offered.
    func abandon() {
        autosaveTask?.cancel()
        isDiscarded = true
    }

    /// Go on without a removed account: links to deleted messages go. A
    /// draft of it has no saved draft any more, and becomes one of another
    /// account, with that account's signature in place of an untouched one,
    /// only when that account is given.
    ///
    /// - Parameters:
    ///   - removed: The removed account.
    ///   - accounts: The accounts left.
    ///   - deleted: The messages deleted with the account.
    ///   - destination: The account the user chose for a draft of the removed one.
    func leaveRemovedAccount(
        _ removed: Int64, for accounts: [AccountInfo], withoutMessages deleted: Set<UInt64>, movingTo destination: Int64? = nil
    ) {
        let wasUntouched: Bool = isUntouched
        let isOfRemoved: Bool = draft.accountID == removed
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
        guard isOfRemoved else {
            if wasUntouched {
                startsFresh(with: draft)
            }
            return
        }
        savedDraftID = nil
        savedContent = nil
        lastSavedAt = nil
        saveError = nil
        storedForwardLink = nil
    }
}
