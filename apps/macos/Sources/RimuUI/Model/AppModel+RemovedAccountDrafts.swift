import Foundation
import RimuCore

/// What becomes of drafts that are open while their account is removed: the
/// core deleted the saved ones with the account, and could not save them for
/// it any more.
extension AppModel {
    /// Move a draft open in a compose window to another account, as a new
    /// draft that is saved there, so nothing the user is writing is lost;
    /// with no account left the window closes. A quick reply goes with its
    /// conversation, as does a draft kept without a window. A draft of
    /// another account that answers a deleted message no longer names it.
    ///
    /// - Parameters:
    ///   - accountID: The removed account.
    ///   - mailboxes: The mailboxes it had.
    func settleDrafts(ofRemoved accountID: Int64, mailboxes: Set<Int64>) async {
        let accounts: [AccountInfo] = sidebar.accounts.filter { $0.id != accountID }
        for reader in [reader] + conversationTabs.map(\.reader)
        where reader.state.row?.mailboxId.map(mailboxes.contains) == true {
            if let editor = reader.quickReply?.compose {
                editor.abandon()
                reader.quickReply = nil
            }
        }
        for editor in openDrafts where !editor.isDiscarded {
            await editor.saveFinished()
            switch editor.phase {
            case .editing:
                break
            case .sending, .sent:
                continue
            }
            let isOfRemoved: Bool = editor.draft.accountID == accountID
            if isOfRemoved, let id = editor.savedDraftID {
                draftGone(id)
            }
            if isOfRemoved, compose.isKept(editor.id) || accounts.isEmpty {
                editor.abandon()
                compose.remove(editor.id)
                continue
            }
            editor.leaveRemovedAccount(accountID, for: accounts, withoutMessages: await deletedMessages(of: editor))
        }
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
    /// Stop writing this draft anywhere and close its window: the account it
    /// belongs to is gone. No undo is offered.
    func abandon() {
        autosaveTask?.cancel()
        isDiscarded = true
    }

    /// Go on without a removed account: a draft of it becomes a new draft of
    /// the first account left, with that account's signature in place of an
    /// untouched one; links to deleted messages go.
    ///
    /// - Parameters:
    ///   - removed: The removed account.
    ///   - accounts: The accounts left, at least one when the draft is the removed account's.
    ///   - deleted: The messages deleted with the account.
    func leaveRemovedAccount(_ removed: Int64, for accounts: [AccountInfo], withoutMessages deleted: Set<UInt64>) {
        let wasUntouched: Bool = isUntouched
        if let message = forwardOf, deleted.contains(message) {
            forwardOf = nil
        }
        if let message = draft.forwardOf, deleted.contains(message) {
            draft.forwardOf = nil
        }
        if let message = draft.inReplyTo, deleted.contains(message) {
            draft.inReplyTo = nil
        }
        self.accounts = accounts
        if draft.accountID == removed, let next = accounts.first {
            savedDraftID = nil
            savedContent = nil
            lastSavedAt = nil
            saveError = nil
            storedForwardLink = nil
            setAccount(next.id)
        }
        if wasUntouched {
            startsFresh(with: draft)
        }
    }
}
