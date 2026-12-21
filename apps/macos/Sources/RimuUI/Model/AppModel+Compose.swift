import Foundation
import RimuCore

/// Compose, reply and send with undo: the main window model's side of writing mail.
extension AppModel {
    /// The account new messages are sent from: the one owning the conversation
    /// of the message window with the keyboard or of the shown mail tab, else the shown mailbox's; in a view that spans
    /// accounts (smart mailboxes, search) the "New mail from" account
    /// (Settings › General), which is the first account unless one was chosen.
    var composeAccount: AccountInfo? {
        if let mailboxID = detached?.reader.state.row?.mailboxId, let account = sidebar.account(owning: mailboxID) {
            return account
        }
        if let accountID = listAccountID, let account = sidebar.accounts.first(where: { $0.id == accountID }) {
            return account
        }
        return newMailAccount
    }

    /// Open a compose window for a new message, starting with the account's signature.
    public func composeNew() {
        guard let account = composeAccount else {
            notice = "Add an account first"
            return
        }
        openCompose(ComposeDraft.new(from: account), focus: .to)
    }

    /// Reply to the open message (in the shown tab) in the quick-reply box
    /// under the conversation (`r` reopens a draft of it in its own mode);
    /// without an open conversation, in a compose window.
    ///
    /// - Parameter all: Whether to reply to everyone.
    public func reply(all: Bool) async {
        if activeReader.state.row != nil {
            await openQuickReply(all ? .replyAll : nil)
            return
        }
        guard let id = actionRow?.id else {
            return
        }
        await reply(to: id, all: all)
    }

    /// Open a compose window replying to one message of the conversation.
    ///
    /// - Parameters:
    ///   - id: The message (its own reply button, or the newest expanded one).
    ///   - all: Whether to reply to everyone.
    public func reply(to id: UInt64, all: Bool) async {
        let service: MailService = self.service
        do {
            let info: DraftInfo = try await Background.run { try service.replyDraft(messageId: id, replyAll: all) }
            openCompose(
                ComposeDraft.answering(
                    info, signature: signature(of: info.accountId, for: .reply, originalApart: info.quoted != nil)),
                focus: .body)
        } catch {
            notice = "Could not start the reply: \(ErrorText.describe(error))"
        }
    }

    /// What to write for an account's signature in a reply or forward sent from it.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - kind: The kind of mail (a reply or a forward).
    ///   - originalApart: Whether the draft carries its original apart from
    ///     its text (`DraftInfo.quoted`); a reply that does has its
    ///     signature placed as a forward's.
    ///   - adds: The message's own choice ("Add signature"); `nil` follows
    ///     the account's switch for that kind of mail.
    /// - Returns: The signature to write and where; none when the account
    ///   has no signature, the message is not signed, or the account is unknown.
    func signature(of accountID: Int64, for kind: DraftKind, originalApart: Bool, adds: Bool? = nil) -> DraftSignature {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return .none
        }
        return account.draftSignature(for: kind.layout(originalApart: originalApart), adds: adds ?? account.signs(kind))
    }

    /// Whether an account signs a kind of mail by itself: what a message's
    /// "Add signature" checkbox starts with.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - kind: The kind of mail.
    /// - Returns: The account's switch; `false` for an unknown account.
    func signsByDefault(_ accountID: Int64, _ kind: DraftKind) -> Bool {
        sidebar.accounts.first { $0.id == accountID }?.signs(kind) ?? false
    }

    /// Reload the saved drafts list off the main thread; keeps the old list on failure.
    public func refreshDrafts() async {
        let service: MailService = self.service
        if let loaded = try? await Background.run({ try service.drafts() }) {
            drafts = loaded
        }
    }

    /// Reopen a saved draft: bring its window forward if it is open, else load
    /// it and open a compose window that keeps saving to the same draft.
    ///
    /// - Parameter id: The draft id.
    public func openSavedDraft(_ id: Int64) async {
        if let open = compose.models.values.first(where: { $0.savedDraftID == id }) {
            compose.requestWindow(open.id)
            return
        }
        let service: MailService = self.service
        do {
            let info: DraftInfo = try await Background.run { try service.loadDraft(draftId: id) }
            openCompose(ComposeDraft(info: info), focus: .body, savedDraftID: id)
        } catch {
            notice = "Could not open the draft: \(ErrorText.describe(error))"
            await refreshDrafts()
        }
    }

    /// Register a draft and ask the view to open its window.
    ///
    /// - Parameters:
    ///   - draft: The starting draft.
    ///   - focus: Where the cursor starts.
    ///   - savedDraftID: The saved draft it continues, if any.
    func openCompose(_ draft: ComposeDraft, focus: ComposeFocus, savedDraftID: Int64? = nil) {
        compose.open(makeComposeModel(draft, focus: focus, savedDraftID: savedDraftID))
    }

    /// A compose model wired to the app: the drafts list refreshes after it
    /// saves, a send offers undo and schedules delivery (`handleSent`), a
    /// discard offers undo and a failed quick-reply save shows the error
    /// toast (`wireDraftCallbacks`). Used by compose windows and quick replies alike.
    ///
    /// - Parameters:
    ///   - draft: The starting draft.
    ///   - focus: Where the cursor starts.
    ///   - savedDraftID: The saved draft it continues, if any.
    /// - Returns: The model (not registered with the compose center).
    func makeComposeModel(_ draft: ComposeDraft, focus: ComposeFocus, savedDraftID: Int64? = nil) -> ComposeModel {
        let model: ComposeModel = ComposeModel(
            draft: draft,
            accounts: sidebar.accounts,
            initialFocus: focus,
            service: service,
            previewDebounce: previewDebounce,
            suggestionDebounce: suggestionDebounce,
            autosaveDelay: autosaveDelay,
            savedDraftID: savedDraftID
        )
        model.onDraftsChanged = { [weak self] in
            Task { await self?.refreshDrafts() }
        }
        model.undoSendSeconds = { [weak self] in self?.general.undoSendSeconds ?? GeneralSettings.defaultUndoSendSeconds }
        model.reducesNewImages = { [weak self] in self?.general.reducesNewImages ?? false }
        model.onSent = { [weak self] model, outboxID in
            // A quick reply has no window: register it so an undone send finds it.
            self?.compose.track(model)
            self?.handleSent(model, outboxID: outboxID)
        }
        wireDraftCallbacks(model)
        wireAttachmentWarning(model)
        return model
    }

    /// A message was scheduled ("Send Later"): the bar reads "Scheduled
    /// for Wed 08:00" with Undo, which takes the message back into a
    /// compose window; the Outbox shows it, its compose window is dropped,
    /// and the due timer waits for its time.
    ///
    /// - Parameters:
    ///   - model: The compose window's model.
    ///   - outboxID: The queued message.
    ///   - scheduled: When it is sent.
    func handleScheduled(_ model: ComposeModel, outboxID: Int64, for scheduled: Date) {
        undo.present(
            UndoOffer(
                kind: .scheduledSend(outboxID: outboxID),
                label: "Scheduled for \(LaterTimes.label(scheduled, now: environment.now()))"))
        let draftID: UUID = model.id
        queuedRefreshTask = Task { @MainActor [weak self] in
            await self?.showQueuedMessage()
            guard let self else {
                return
            }
            if let sent = self.compose.model(for: draftID), sent.phase != .editing {
                self.compose.remove(draftID)
            }
            await self.outbox.refresh()
            await self.armDueTimer()
        }
    }

    /// After the core queued a message: offer undo for as long as its
    /// undo-send delay (no offer when undo send is off), show it in the
    /// outbox, its conversation (an "Outgoing message" row) and the list at
    /// once (`showQueuedMessage`), and deliver that account's mail once the
    /// delay has passed (`DeliveryCoordinator`, which does not wait for a
    /// sync round; at once when undo send is off).
    ///
    /// - Parameters:
    ///   - model: The sent draft (its window closes itself).
    ///   - outboxID: The outbox id for `cancelSend`.
    func handleSent(_ model: ComposeModel, outboxID: Int64) {
        if let scheduled = model.sentScheduledFor {
            handleScheduled(model, outboxID: outboxID, for: scheduled)
            return
        }
        let undoSeconds: Int = model.sentUndoSeconds
        if undoSeconds > 0 {
            undo.present(
                UndoOffer(
                    kind: .send(outboxID: outboxID, draftID: model.id), label: "Sending…", accountID: model.draft.accountID),
                lifetime: .seconds(undoSeconds))
        }
        delivery.schedule(
            .send(outboxID: outboxID, accountID: model.draft.accountID),
            after: DeliveryCoordinator.sendDelay(undoSeconds: undoSeconds))
        queuedRefreshTask = Task { @MainActor [weak self] in
            await self?.showQueuedMessage()
        }
        let delay: Duration = sendFollowUpDelay(undoSeconds: undoSeconds)
        let draftID: UUID = model.id
        sendFollowUpTask = Task { @MainActor [weak self] in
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
            await self.outbox.refresh()
        }
    }

    /// Undo a send: take the message out of the outbox and reopen its draft
    /// where it was written; its row leaves the conversation and the list
    /// row goes back to where it was.
    ///
    /// - Parameters:
    ///   - outboxID: The outbox id.
    ///   - draftID: The compose window id.
    func undoSend(outboxID: Int64, draftID: UUID) async {
        delivery.cancelSend(outboxID: outboxID)
        let service: MailService = self.service
        do {
            let cancelled: Bool = try await Background.run { try service.cancelSend(outboxId: outboxID) }
            await outbox.refresh()
            await refreshLive()
            guard cancelled else {
                notice = "Too late to undo: the message is already on its way."
                return
            }
            guard let model = compose.model(for: draftID) else {
                notice = "The send was cancelled, but its draft is gone."
                return
            }
            model.reopenAfterUndo()
            // The core deleted the saved draft when the message was queued; save it again.
            await model.saveNow(force: true)
            if let quick = quickReply(composeID: draftID) {
                // A quick reply comes back in its box, not in a window.
                compose.remove(draftID)
                quick.open()
            } else {
                compose.requestWindow(draftID)
            }
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
        }
    }
}

/// Forwarding and the keyboard's "open" and "go to" commands.
extension AppModel {
    /// Forward the open message (`f`, the Forward button) in the quick-reply
    /// box under the conversation; without an open conversation, open the
    /// core's forward draft (no recipients, "Fwd:" subject, the forwarded text
    /// and the original's attachments) in a compose window; see `forward(_:)`.
    public func forward() async {
        if activeReader.state.row != nil {
            await openQuickReply(.forward)
            return
        }
        guard let id = actionRow?.id else {
            return
        }
        await forward(id)
    }

    /// Open the forward draft of a message; a failure shows the error toast
    /// "Couldn't start forwarding", whose Retry tries the same message again.
    ///
    /// - Parameter id: The message.
    func forward(_ id: UInt64) async {
        let service: MailService = self.service
        do {
            let info: DraftInfo = try await Background.run { try service.forwardDraft(messageId: id) }
            openCompose(ComposeDraft.answering(info, signature: signature(of: info.accountId, for: .forward, originalApart: info.quoted != nil)), focus: .to)
        } catch {
            showErrorToast(.forwardNotStarted) { [weak self] in await self?.forward(id) }
        }
    }

    /// `o`: open the selected row in the reading pane (the first row when
    /// none is selected) and give the list the keyboard, as a click does.
    func openSelectedConversation() async {
        guard tabs.active == nil else {
            return
        }
        switch list.selection {
        case .conversation(let id):
            await activate(id)
        case .child(let row, let message):
            await activateChild(row: row, message: message)
        case .none:
            guard let first = list.rows.first else {
                return
            }
            await activate(first.id)
        }
        focusRequest = .list
    }

    /// `g` `i`: show All inboxes in the mailbox tab.
    func goToInbox() async {
        tabs.selectMailbox()
        await select(.smart(.allInboxes))
    }
}
