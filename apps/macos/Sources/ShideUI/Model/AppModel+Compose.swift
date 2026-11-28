import Foundation
import ShideCore

/// Compose, reply and send with undo: the main window model's side of writing mail.
extension AppModel {
    /// The account new messages are sent from: the one owning the shown mailbox,
    /// else the open message's, else the first.
    var composeAccount: AccountInfo? {
        let mailboxID: Int64? = list.mailboxContext ?? list.selectedRow?.mailboxId
        if let mailboxID, let account = sidebar.account(owning: mailboxID) {
            return account
        }
        return sidebar.accounts.first
    }

    /// Open a compose window for a new message, starting with the account's signature.
    public func composeNew() {
        guard let account = composeAccount else {
            notice = "Add an account with the `shide` CLI before writing mail."
            return
        }
        openCompose(ComposeDraft.new(from: account), focus: .to)
    }

    /// Open a compose window replying to the open message, cursor above the quote.
    ///
    /// - Parameter all: Whether to reply to everyone.
    public func reply(all: Bool) async {
        guard let row = list.selectedRow else {
            return
        }
        let service: MailService = self.service
        let id: UInt64 = row.id
        do {
            let info: DraftInfo = try await Background.run { try service.replyDraft(messageId: id, replyAll: all) }
            openCompose(ComposeDraft(info: info), focus: .body)
        } catch {
            notice = "Could not start the reply: \(ErrorText.describe(error))"
        }
    }

    /// Register a draft and ask the view to open its window.
    ///
    /// - Parameters:
    ///   - draft: The starting draft.
    ///   - focus: Where the cursor starts.
    func openCompose(_ draft: ComposeDraft, focus: ComposeFocus) {
        let model: ComposeModel = ComposeModel(
            draft: draft,
            accounts: sidebar.accounts,
            initialFocus: focus,
            service: service,
            previewDebounce: previewDebounce,
            suggestionDebounce: suggestionDebounce
        )
        model.onSent = { [weak self] model, outboxID in
            self?.handleSent(model, outboxID: outboxID)
        }
        compose.open(model)
    }

    /// After the core queued a message: offer undo, show it in the outbox,
    /// and sync once the undo window has passed so it actually goes out.
    ///
    /// - Parameters:
    ///   - model: The sent draft (its window closes itself).
    ///   - outboxID: The outbox id for `cancelSend`.
    func handleSent(_ model: ComposeModel, outboxID: Int64) {
        undo.present(UndoOffer(kind: .send(outboxID: outboxID, draftID: model.id), label: "Sending…"))
        let delay: Duration = sendSyncDelay
        let draftID: UUID = model.id
        sendFollowUpTask = Task { @MainActor [weak self] in
            await self?.outbox.refresh(accounts: self?.sidebar.accounts ?? [])
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self else {
                return
            }
            if let sent = self.compose.model(for: draftID), sent.phase != .editing {
                self.compose.remove(draftID)
            }
            await self.syncNow()
            await self.outbox.refresh(accounts: self.sidebar.accounts)
        }
    }

    /// Undo a send: take the message out of the outbox and reopen its draft.
    ///
    /// - Parameters:
    ///   - outboxID: The outbox id.
    ///   - draftID: The compose window id.
    func undoSend(outboxID: Int64, draftID: UUID) async {
        let service: MailService = self.service
        do {
            let cancelled: Bool = try await Background.run { try service.cancelSend(outboxId: outboxID) }
            await outbox.refresh(accounts: sidebar.accounts)
            guard cancelled else {
                notice = "Too late to undo: the message is already on its way."
                return
            }
            guard let model = compose.model(for: draftID) else {
                notice = "The send was cancelled, but its draft is gone."
                return
            }
            model.reopenAfterUndo()
            compose.requestWindow(draftID)
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
        }
    }
}
