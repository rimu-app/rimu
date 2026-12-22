import Foundation
import RimuCore

/// The quick-reply box under a conversation: opening it (`r`, `a`, `f`, the
/// idle row, a message's reply button), changing its mode or target, its
/// keys, Esc (keep as a draft), `⌘O` (full editor) and sending. The draft,
/// saving, sending and undo are the compose code (`ComposeModel`).
extension AppModel {
    /// Open the shown conversation's quick reply.
    ///
    /// An open or closed reply of this conversation that is still being
    /// written comes back (in the requested mode and to the requested message
    /// when they differ); else a saved reply or quick-reply forward draft of
    /// the conversation is restored (then switched to the requested mode);
    /// else a new one starts from the core's reply or forward draft.
    ///
    /// - Parameters:
    ///   - mode: How to answer; `nil` (`r`, a click on the idle field) keeps
    ///     a draft's own mode and message (the focused message once `n`/`p`
    ///     were used), else replies.
    ///   - messageID: The message to answer; `nil` for the reply target
    ///     (the focused message after `n`/`p`, else the newest expanded).
    public func openQuickReply(_ mode: QuickReplyMode?, to messageID: UInt64? = nil) async {
        let reader: ReaderModel = activeReader
        guard let row = reader.state.row, let target = messageID ?? reader.replyTargetID else {
            return
        }
        let newest: UInt64 = reader.state.messages.last?.id ?? row.id
        if let existing = reader.quickReply, existing.threadID == row.threadId, existing.isEditing {
            existing.newestID = newest
            await reopen(existing, mode: mode, to: messageID ?? (mode == nil && !reader.showsFocus ? existing.targetID : target))
            return
        }
        if let entry = savedQuickReplyEntry(threadID: row.threadId) {
            // The saved draft has one editor: where it is open already, that one is shown.
            if compose.isQueueing(entry.id) {
                return
            }
            if let editor = editor(ofDraft: entry.id) {
                showInWindow(editor)
                return
            }
            if let restored = await restoreQuickReply(entry, threadID: row.threadId, newest: newest) {
                reader.quickReply = restored
                await reopen(
                    restored, mode: mode, to: messageID ?? (mode == nil && !reader.showsFocus ? restored.targetID : target))
                return
            }
            // Not restored because it was opened elsewhere, or began to be queued, meanwhile.
            if compose.isQueueing(entry.id) {
                return
            }
            if let editor = editor(ofDraft: entry.id) {
                showInWindow(editor)
                return
            }
        }
        let newMode: QuickReplyMode = mode ?? .reply
        guard let info = await quickReplyDraft(newMode, to: target) else {
            return
        }
        let draft: ComposeDraft = QuickReplyModel.committingRecipients(
            ComposeDraft.answering(
                info, signature: signature(of: info.accountId, for: newMode.kind, originalApart: info.quoted != nil)))
        let model: ComposeModel = makeComposeModel(draft, focus: Self.composeFocus(for: newMode))
        reader.quickReply = QuickReplyModel(
            compose: model, threadID: row.threadId, mode: newMode, targetID: target, newestID: newest,
            original: info.markdown, userText: "", isOpen: true)
    }

    /// Open a quick reply being written, first switching it to another mode
    /// or message when asked.
    ///
    /// - Parameters:
    ///   - quick: The quick reply.
    ///   - mode: The mode asked for; `nil` keeps its own.
    ///   - target: The message to answer.
    private func reopen(_ quick: QuickReplyModel, mode: QuickReplyMode?, to target: UInt64) async {
        let wanted: QuickReplyMode = mode ?? quick.mode
        if wanted != quick.mode || target != quick.targetID {
            await retargetQuickReply(quick, mode: wanted, to: target)
        }
        quick.open()
    }

    /// Restore a conversation's saved quick-reply draft into a closed box,
    /// so its idle field shows the draft (mode icon, first line, "Draft").
    /// Nothing happens when the reader already has a reply being written or
    /// the conversation has no saved draft.
    ///
    /// - Parameter reader: The reader showing the conversation.
    public func loadSavedQuickReply(in reader: ReaderModel) async {
        guard let row = reader.state.row, reader.quickReply?.isEditing != true,
            let entry = savedQuickReplyEntry(threadID: row.threadId), !compose.isQueueing(entry.id),
            editor(ofDraft: entry.id) == nil
        else {
            return
        }
        let newest: UInt64 = reader.state.messages.last?.id ?? row.id
        guard let restored = await restoreQuickReply(entry, threadID: row.threadId, newest: newest),
            reader.state.row?.threadId == row.threadId, reader.quickReply?.isEditing != true
        else {
            return
        }
        reader.quickReply = restored
    }

    /// The saved draft that belongs to a conversation's quick reply: a reply
    /// to one of its messages, or a forward started from its quick reply.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The newest such draft, or `nil`.
    func savedQuickReplyEntry(threadID: Int64) -> DraftEntry? {
        drafts.first { $0.replyThreadId == threadID || $0.forwardThreadId == threadID }
    }

    /// Switch the open quick reply's mode (the mode menu): recipients and
    /// subject come from the core's draft for that mode.
    ///
    /// - Parameter mode: The new mode.
    public func setQuickReplyMode(_ mode: QuickReplyMode) async {
        guard let quick = activeReader.quickReply, quick.mode != mode else {
            return
        }
        await retargetQuickReply(quick, mode: mode, to: quick.targetID)
    }

    /// Choose a mode in the mode menu (a click, or Return on the highlighted
    /// row): the menu closes and the box switches to it.
    ///
    /// - Parameter mode: The mode; `nil` chooses the highlighted row.
    public func chooseQuickReplyMode(_ mode: QuickReplyMode? = nil) async {
        guard let quick = activeReader.quickReply, let chosen = mode ?? quick.modeMenu?.highlighted else {
            return
        }
        quick.closeModeMenu()
        await setQuickReplyMode(chosen)
    }

    /// "Reply to the latest instead": answer the newest message, with its recipients.
    public func replyToLatestInstead() async {
        guard let quick = activeReader.quickReply, quick.isEarlier else {
            return
        }
        await retargetQuickReply(quick, mode: quick.mode, to: quick.newestID)
    }

    /// Send the open quick reply as compose sends (the quote included, and
    /// the signature while "Add signature" is ticked; undo bar, delivery); the box goes back to the idle row.
    /// Without any recipient nothing is sent: the box stays open in its
    /// "Add a recipient" state with the caret in the address input.
    public func sendQuickReply() async {
        guard let quick = activeReader.quickReply else {
            return
        }
        if await quick.compose.send() != nil {
            quick.close()
        } else if quick.compose.needsRecipient {
            quick.requestRecipientFocus()
        }
    }

    /// Esc: close the box to the idle row and save the text as a draft of
    /// the conversation, so opening it again restores it (a saved draft
    /// with nothing of the user's left is deleted instead). When that save
    /// fails the box opens again with its text (and the error toast shows).
    public func closeQuickReply() {
        guard let quick = activeReader.quickReply else {
            return
        }
        quick.close()
        focusRequest = .list
        guard quick.compose.shouldSave else {
            return
        }
        Task {
            await quick.compose.windowDidClose()
            if quick.compose.saveError != nil, quick.isEditing {
                quick.open()
            }
        }
    }

    /// The trash button: discard the reply's draft (deleting a saved one),
    /// close the box to the idle row and offer "Draft discarded" with undo,
    /// which brings the box back with everything it had.
    public func discardQuickReply() async {
        guard let quick = activeReader.quickReply else {
            return
        }
        await discard(quick)
    }

    /// Discard a quick reply's draft and close its box; the box stays
    /// when the saved draft could not be deleted.
    ///
    /// - Parameter quick: The quick reply.
    func discard(_ quick: QuickReplyModel) async {
        await quick.compose.discard()
        guard quick.compose.isDiscarded else {
            // The saved draft could not be deleted: the box stays, with the error.
            return
        }
        quick.close()
        focusRequest = .list
        // Registered so the undo finds the draft even after the box is replaced.
        compose.track(quick.compose)
    }

    /// `⌘O`: move the reply into a compose window with everything it has
    /// (recipients, From, subject, text with signature and quote,
    /// attachments, the "Add signature" choice) and close the box.
    public func openQuickReplyInFullEditor() {
        let reader: ReaderModel = activeReader
        guard let quick = reader.quickReply else {
            return
        }
        reader.quickReply = nil
        // The compose window shows the whole text: the attachment check reads all of it.
        quick.compose.attachmentWarning.ownText = nil
        quick.compose.templates.fillsLater = true
        compose.open(quick.compose)
    }

    /// A key while a field of the open box is edited.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true` when the box used it; `false` sends it on to the field.
    public func handleQuickReplyKey(_ key: QuickReplyKey) -> Bool {
        guard let quick = activeReader.quickReply, quick.isOpen else {
            return false
        }
        if quick.handleAddressKey(key) {
            return true
        }
        switch key {
        case .deleteBackward:
            return false
        case .fullEditor:
            openQuickReplyInFullEditor()
            return true
        case .compose(.send):
            Task { await sendQuickReply() }
            return true
        case .compose(let composeKey):
            let outcome: ComposeKeyOutcome = quick.compose.handle(composeKey)
            // Return in the From menu may have switched the account and its signature.
            quick.syncTail()
            switch outcome {
            case .handled:
                return true
            case .ignored:
                return false
            case .close:
                closeQuickReply()
                return true
            }
        }
    }

    /// Whether the box takes typing keys now: it is open and the search
    /// field does not have the keyboard.
    public var quickReplyOwnsTyping: Bool {
        activeReader.quickReply?.isOpen == true && !searchFieldFocused
    }

    /// The first line of a saved reply (or quick-reply forward) draft of a
    /// conversation, for its idle row.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The line, or `nil` when the conversation has no saved reply.
    public func savedQuickReplyLine(threadID: Int64) -> String? {
        savedQuickReplyEntry(threadID: threadID).flatMap { QuickReplyText.firstLine(of: $0.preview) }
    }

    /// The quick reply whose draft is a compose model, in any reader.
    ///
    /// - Parameter composeID: The compose model's id.
    /// - Returns: The quick reply, or `nil` for a compose window's draft.
    func quickReply(composeID: UUID) -> QuickReplyModel? {
        ([reader] + conversationTabs.map(\.reader)).compactMap(\.quickReply).first { $0.compose.id == composeID }
    }

    /// Where a new quick reply's cursor starts.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: To for a forward, else the body.
    static func composeFocus(for mode: QuickReplyMode) -> ComposeFocus {
        switch mode {
        case .reply, .replyAll:
            return .body
        case .forward:
            return .to
        }
    }

    /// Fetch the core's draft for a mode and message and retarget the reply to it.
    ///
    /// - Parameters:
    ///   - quick: The quick reply.
    ///   - mode: The mode.
    ///   - target: The message answered.
    private func retargetQuickReply(_ quick: QuickReplyModel, mode: QuickReplyMode, to target: UInt64) async {
        guard let info = await quickReplyDraft(mode, to: target) else {
            return
        }
        quick.retarget(info, mode: mode, targetID: target)
    }

    /// The core's reply or forward draft; a failure shows the usual notice
    /// (a reply) or the "Couldn't start forwarding" toast with Retry.
    ///
    /// - Parameters:
    ///   - mode: The mode.
    ///   - target: The message answered.
    /// - Returns: The draft, or `nil` when the core failed.
    private func quickReplyDraft(_ mode: QuickReplyMode, to target: UInt64) async -> DraftInfo? {
        let service: MailService = self.service
        do {
            switch mode {
            case .reply:
                return try await Background.run { try service.replyDraft(messageId: target, replyAll: false) }
            case .replyAll:
                return try await Background.run { try service.replyDraft(messageId: target, replyAll: true) }
            case .forward:
                return try await Background.run { try service.forwardDraft(messageId: target) }
            }
        } catch {
            switch mode {
            case .reply, .replyAll:
                notice = "Could not start the reply: \(ErrorText.describe(error))"
            case .forward:
                showErrorToast(.forwardNotStarted) { [weak self] in await self?.openQuickReply(.forward, to: target) }
            }
            return nil
        }
    }

    /// Restore a saved draft of the conversation into a closed box: the
    /// box edits what is above the generated tail (`QuickReplyText`). A
    /// linked forward comes back as a forward of its message; a reply is a
    /// reply or a reply all as `QuickReplyText.savedReplyMode` derives it
    /// from its recipients (the mode itself is not stored).
    ///
    /// - Parameters:
    ///   - entry: The saved draft.
    ///   - threadID: The conversation.
    ///   - newest: The conversation's newest message.
    /// - Returns: The quick reply, or `nil` when the draft could not be read,
    ///   or is open in another editor or being queued by the time it was read.
    private func restoreQuickReply(_ entry: DraftEntry, threadID: Int64, newest: UInt64) async -> QuickReplyModel? {
        // What was read is of use only if nothing wrote, deleted or queued
        // the draft meanwhile: else it is read again, and a draft that is
        // gone by then is not restored.
        for _ in 0..<4 {
            let changesBefore: Int = compose.timesChanged(entry.id)
            if let restored = await readQuickReply(entry, threadID: threadID, newest: newest) {
                return restored
            }
            if compose.timesChanged(entry.id) == changesBefore {
                return nil
            }
        }
        return nil
    }

    /// One attempt of `restoreQuickReply`.
    ///
    /// - Parameters:
    ///   - entry: The saved draft.
    ///   - threadID: The conversation.
    ///   - newest: The conversation's newest message.
    /// - Returns: The quick reply, or `nil` when the draft could not be
    ///   read, changed while it was read, or is open or being queued.
    private func readQuickReply(_ entry: DraftEntry, threadID: Int64, newest: UInt64) async -> QuickReplyModel? {
        let service: MailService = self.service
        let draftID: Int64 = entry.id
        // A box that is closing on this draft writes its last text first.
        await compose.closingFinished(ofDraft: draftID)
        let changesBefore: Int = compose.timesChanged(draftID)
        guard !compose.isQueueing(draftID), editor(ofDraft: draftID) == nil,
            let info = try? await Background.run({ try service.loadDraft(draftId: draftID) })
        else {
            return nil
        }
        let mode: QuickReplyMode
        let target: UInt64
        let fresh: DraftInfo?
        if let forwarded = entry.forwardOf {
            mode = .forward
            target = forwarded
            fresh = try? await Background.run { try service.forwardDraft(messageId: forwarded) }
        } else {
            target = info.inReplyTo ?? newest
            let reply: DraftInfo? = try? await Background.run { try service.replyDraft(messageId: target, replyAll: false) }
            let all: DraftInfo? = try? await Background.run { try service.replyDraft(messageId: target, replyAll: true) }
            mode = QuickReplyText.savedReplyMode(
                draft: info.to + info.cc, reply: (reply?.to ?? []) + (reply?.cc ?? []), replyAll: (all?.to ?? []) + (all?.cc ?? []))
            fresh = mode == .replyAll ? all : reply
        }
        let original: String? = fresh?.markdown
        // The draft's own choice; one saved before the choice existed follows the account.
        let accountSigns: Bool = signsByDefault(info.accountId, mode.kind)
        let adds: Bool = info.addsSignature ?? accountSigns
        let tail: String =
            original.map {
                QuickReplyText.tail(
                    original: $0,
                    signature: signature(of: info.accountId, for: mode.kind, originalApart: info.quoted != nil, adds: adds))
            } ?? ""
        let user: String? = original == nil ? nil : QuickReplyText.userPart(of: info.markdown, tail: tail)
        var saved: ComposeDraft = QuickReplyModel.committingRecipients(ComposeDraft(info: info))
        saved.addsSignature = adds
        // While it was read: Undo began to queue it, it was written, sent
        // or deleted (what was read is old then), or it was opened elsewhere.
        await compose.closingFinished(ofDraft: draftID)
        guard !compose.isQueueing(draftID), compose.timesChanged(draftID) == changesBefore, editor(ofDraft: draftID) == nil
        else {
            return nil
        }
        let model: ComposeModel = makeComposeModel(saved, focus: .body, savedDraftID: draftID)
        // A message out of the Outbox stays a draft with nothing typed in it.
        model.isCancelledMessage = (try? await Background.run { try service.draftIsCancelledMessage(draftId: draftID) }) ?? false
        guard !compose.isQueueing(draftID), compose.timesChanged(draftID) == changesBefore, editor(ofDraft: draftID) == nil
        else {
            return nil
        }
        model.storedForwardLink = ForwardLink(draftID: draftID, messageID: entry.forwardOf)
        if let fresh, user != nil {
            // Untouched means "as a new box would start", not "as it was saved":
            // a draft restored with nothing of the user's is deleted on close.
            model.startsFresh(
                with: Self.savedStart(
                    fresh, signature: signature(of: info.accountId, for: mode.kind, originalApart: fresh.quoted != nil),
                    addsSignature: accountSigns,
                    saved: model.draft))
        }
        return QuickReplyModel(
            compose: model, threadID: threadID, mode: mode, targetID: target, newestID: newest,
            original: original ?? "", userText: user ?? info.markdown, isOpen: false, hasTail: user != nil)
    }

    /// What a new quick reply would start with, as it reads after a save and
    /// a reload, to compare a restored draft with: addresses as the core
    /// stores them, and the saved draft's own attachment rows where it holds
    /// exactly the files the core's draft comes with.
    ///
    /// - Parameters:
    ///   - fresh: The core's reply or forward draft for the saved mode and message.
    ///   - signature: What to write for the sending account's signature.
    ///   - addsSignature: Whether a new box is signed: the account's switch for the kind of mail.
    ///   - saved: The restored draft.
    /// - Returns: The starting draft.
    static func savedStart(
        _ fresh: DraftInfo, signature: DraftSignature, addsSignature: Bool, saved: ComposeDraft
    ) -> ComposeDraft {
        var answering: ComposeDraft = ComposeDraft.answering(fresh, signature: signature)
        answering.addsSignature = addsSignature
        var start: ComposeDraft = QuickReplyModel.committingRecipients(ComposeDraft(info: answering.info()))
        let files: ([ComposeAttachment]) -> [DraftFile] = { attachments in
            attachments.map { $0.file(referencedIn: saved.markdown, quotedHTML: saved.quoted?.html) }
        }
        if files(start.attachments) == files(saved.attachments) {
            start.attachments = saved.attachments
        }
        return start
    }
}
