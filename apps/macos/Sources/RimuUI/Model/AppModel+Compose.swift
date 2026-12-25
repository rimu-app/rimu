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

    /// Run a command from a click or a key. What it acts on is taken now
    /// (`CommandTarget`), and so is what Reply, Reply all and Forward answer
    /// (`ReplyOrigin`): it is that also when another tab comes forward, or
    /// another message is focused or selected, before the command's task runs.
    /// Esc out of a selection and the commands that move the cursor
    /// (`moveCursorNow`) do so at once, so that a command right after them acts on what is seen.
    /// While a command given before still changes what this one is to act on
    /// (it archives, selects all, opens a mailbox), all of that is done once
    /// it has, or not at all when it does not get there (`CommandOrder`).
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - reader: The reader clicked in; `nil` for the active one.
    /// - Returns: The command's task.
    @discardableResult
    public func start(_ command: MailCommand, in reader: ReaderModel? = nil) -> Task<Void, Never> {
        let window: MailTab? = messageWindows.focused
        let order: CommandOrder = window?.commandOrder ?? commandOrder
        guard mustWait(command, in: order) else {
            return begin(command, in: reader, order: order)
        }
        let turn: CommandTurn = order.enqueue { [self] turn in
            // It was meant for the window it was given in; Undo is for the whole app.
            guard messageWindows.focused === window || command == .undo else {
                order.end(turn, arrived: false)
                return Task {}
            }
            return begin(command, in: reader, order: order, as: turn)
        }
        return Task { await turn.finished() }
    }

    /// Begin a command that waits for no other: move the cursor, or take
    /// what the command acts on, now (`start`).
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - reader: The reader clicked in; `nil` for the active one.
    ///   - order: The order of the window it was given in.
    ///   - given: Its turn, when it waited. It ends here for a command that changes nothing for the next one.
    /// - Returns: The command's task.
    private func begin(
        _ command: MailCommand, in reader: ReaderModel?, order: CommandOrder, as given: CommandTurn? = nil
    ) -> Task<Void, Never> {
        if command == .clearSearch, escapeEndsSelection {
            let move: CursorMove = endSelection()
            return beginning(as: given) { await self.finish(move) }
        }
        if let move = moveCursorNow(command) {
            return beginning(as: given) { await self.finish(move) }
        }
        let origin: ReplyOrigin = replyOrigin(in: reader)
        let target: CommandTarget = commandTarget()
        guard let change = change(by: command, on: target), let turn = takeTurn(change, in: order, as: given) else {
            return beginning(as: given) { await self.perform(command, from: origin, on: target) }
        }
        return Task { await run(command, from: origin, on: target, as: turn, in: order) }
    }

    /// The task of a command after which the next one can begin at once:
    /// that one's task comes after this.
    ///
    /// - Parameters:
    ///   - given: The command's turn, when it waited.
    ///   - work: What is left to do.
    /// - Returns: The task.
    private func beginning(as given: CommandTurn?, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task: Task<Void, Never> = Task { await work() }
        given?.arrive()
        return task
    }

    /// Reply to the open message (in the shown tab) in the quick-reply box
    /// under the conversation (`r` reopens a draft of it in its own mode);
    /// without an open conversation, in a compose window.
    ///
    /// - Parameters:
    ///   - all: Whether to reply to everyone.
    ///   - origin: What it answers, taken when the command was given;
    ///     `nil` for what is shown now.
    public func reply(all: Bool, from origin: ReplyOrigin? = nil) async {
        switch origin ?? replyOrigin() {
        case .conversation(let place):
            await openQuickReply(all ? .replyAll : nil, in: place)
        case .message(let id):
            await reply(to: id, all: all)
        case .nothing:
            return
        }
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
    /// A list that a later refresh has overtaken is not used, and a draft
    /// that went away while the list was read is left out.
    public func refreshDrafts() async {
        let service: MailService = self.service
        draftsRefreshes += 1
        let refresh: Int = draftsRefreshes
        guard let loaded = try? await Background.run({ try service.drafts() }), refresh > draftsShown else {
            return
        }
        draftsShown = refresh
        drafts = loaded.filter { !compose.isGone($0.id) }
    }

    /// Reopen a saved draft: bring its window forward if it is open, move
    /// it into a window if a quick reply holds it, else load it and open
    /// a compose window that keeps saving to the same draft. A saved
    /// draft has one editor: a second one would write over the first.
    /// A draft that Undo of Cancel is queuing is not opened.
    ///
    /// - Parameter id: The draft id.
    public func openSavedDraft(_ id: Int64) async {
        let reading: UUID = workUnderWay.begin(drafts.first { $0.id == id }?.accountId)
        defer { workUnderWay.end(reading) }
        // An editor whose first save made this draft may not have its
        // id yet: it is that draft's editor, or the send that owns it.
        await compose.firstSavesFinished()
        guard !compose.isQueueing(id) else {
            return
        }
        if let editor = editor(ofDraft: id) {
            showInWindow(editor)
            return
        }
        // A quick reply that is closing writes its last text first.
        await compose.closingFinished(ofDraft: id)
        guard !compose.isQueueing(id) else {
            return
        }
        if let editor = editor(ofDraft: id) {
            showInWindow(editor)
            return
        }
        let service: MailService = self.service
        do {
            var read: DraftInfo?
            var cancelled: Bool = false
            // What was read is of use only if nothing wrote, deleted or
            // queued the draft meanwhile: else it is read again, and a
            // draft that is gone by then ends this with the error below.
            for _ in 0..<4 where read == nil {
                let changesBefore: Int = compose.timesChanged(id)
                let loaded: (DraftInfo, Bool) = try await Background.run {
                    (try service.loadDraft(draftId: id), try service.draftIsCancelledMessage(draftId: id))
                }
                await compose.closingFinished(ofDraft: id)
                if compose.timesChanged(id) == changesBefore {
                    (read, cancelled) = loaded
                }
            }
            // While it was read: Undo began to queue it, or it was opened elsewhere.
            guard let info = read, !compose.isQueueing(id) else {
                return
            }
            if let editor = editor(ofDraft: id) {
                showInWindow(editor)
                return
            }
            let model: ComposeModel = makeComposeModel(ComposeDraft(info: info), focus: .body, savedDraftID: id)
            model.isCancelledMessage = cancelled
            compose.open(model)
        } catch {
            notice = "Could not open the draft: \(ErrorText.describe(error))"
            await refreshDrafts()
        }
    }

    /// The editor a saved draft is being written in, if any: a compose
    /// window's, one that closed with text it could not save (both are
    /// with the compose center), or the quick reply of a reader. A box a
    /// reader has left is not one: it saves what it holds and is done.
    ///
    /// - Parameter id: The saved draft.
    /// - Returns: The editor, or `nil` when the draft is not open.
    func editor(ofDraft id: Int64) -> ComposeModel? {
        let boxes: [ComposeModel] = ([reader] + conversationTabs.map(\.reader)).compactMap(\.quickReply)
            .filter(\.isEditing).map(\.compose)
        return (Array(compose.models.values) + boxes).first {
            $0.savedDraftID == id && $0.phase == .editing && !$0.isDiscarded
        }
    }

    /// Show an editor in its compose window: the window comes forward,
    /// or the quick reply that holds the editor gives it to a window, as
    /// `⌘O` does.
    ///
    /// - Parameter editor: The editor.
    func showInWindow(_ editor: ComposeModel) {
        // The compose window shows the whole text: the attachment check reads all of it.
        editor.attachmentWarning.ownText = nil
        editor.templates.fillsLater = true
        if compose.model(for: editor.id) != nil {
            compose.requestWindow(editor.id)
            return
        }
        for reader in [reader] + conversationTabs.map(\.reader) where reader.quickReply?.compose === editor {
            reader.quickReply = nil
        }
        compose.open(editor)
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
        model.takeDraft = { [weak self] id in
            guard let self, let token = self.compose.take(id) else {
                return nil
            }
            // A send or a new Trash of this draft retires the Retry of an earlier failed Trash of it.
            self.retireDiscardRetry(ofDraft: id)
            return token
        }
        model.giveDraftBack = { [weak self] id, token in
            self?.compose.giveBack(id, token)
        }
        model.onDraftTouched = { [weak self, weak model] id in
            self?.draftChanged(id)
            if let model {
                self?.noteWritten(model)
            }
        }
        model.onWorkBegun = { [weak self] model in
            if model.isStoring {
                self?.noteWritten(model)
            }
        }
        model.onDraftGone = { [weak self] id in
            self?.draftGone(id)
        }
        model.onSenderChanged = { [weak self] in
            Task {
                await self?.sidebar.load()
                self?.refreshSendersOfOpenDrafts()
            }
        }
        model.onLeft = { [weak self] model in
            if let id = model.savedDraftID {
                self?.retireDiscardRetry(ofDraft: id)
            }
        }
        model.onDraftsChanged = { [weak self] in
            Task { await self?.refreshDrafts() }
        }
        model.undoSendSeconds = { [weak self] in self?.general.undoSendSeconds ?? GeneralSettings.defaultUndoSendSeconds }
        model.reducesNewImages = { [weak self] in self?.general.reducesNewImages ?? false }
        model.onSent = { [weak self] model, outboxID in
            // It went without what could not be added, from a quick reply's box or the full editor.
            model.failureNoticesEnded()
            // A quick reply has no window: register it so an undone send finds it.
            self?.compose.track(model)
            self?.handleSent(model, outboxID: outboxID)
        }
        model.onAdditionFailed = { [weak self, weak model] reason in
            // A quick reply's box has no line of its own for it.
            // The notice goes with the draft's own line.
            guard let self, let model, !model.isDiscarded, self.quickReply(composeID: model.id) != nil else {
                return
            }
            let failure: UUID = UUID()
            self.report(reason, about: failure)
            model.onAttachmentNoticeEnded = { [weak self] in
                self?.withdrawNotice(about: failure)
            }
        }
        wireDraftCallbacks(model)
        wireAttachmentWarning(model)
        compose.note(model)
        settings.namedDrafts.follow(model)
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
    ///
    /// - Parameter origin: What it forwards, taken when the command was
    ///   given; `nil` for what is shown now.
    public func forward(from origin: ReplyOrigin? = nil) async {
        switch origin ?? replyOrigin() {
        case .conversation(let place):
            await openQuickReply(.forward, in: place)
        case .message(let id):
            await forward(id)
        case .nothing:
            return
        }
    }

    /// Open the forward draft of a message; a failure shows the error toast
    /// "Couldn't start forwarding", whose Retry tries the same message again.
    ///
    /// - Parameter id: The message.
    func forward(_ id: UInt64) async {
        let service: MailService = self.service
        do {
            let info: DraftInfo = try await Background.run { try service.forwardDraft(messageId: id) }
            let draft: ComposeDraft = ComposeDraft.answering(
                info, signature: signature(of: info.accountId, for: .forward, originalApart: info.quoted != nil))
            let model: ComposeModel = makeComposeModel(draft, focus: .to)
            if info.answersEncrypted {
                // Saved with its link, the draft is still known to answer encrypted mail.
                model.forwardOf = id
            }
            compose.open(model)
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
