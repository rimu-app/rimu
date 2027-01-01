import Foundation
import RimuCore

/// What reading a conversation's saved draft for its quick reply gave.
enum QuickReplyRead {
    /// The draft, in a closed box.
    case restored(QuickReplyModel)
    /// The draft is open in another editor, being queued, or changed
    /// while it was read.
    case unavailable
    /// The draft, or whether it is a message out of the Outbox, could
    /// not be read.
    case failed(Error)
}

/// What became of a change of a quick reply's mode or message.
private enum RetargetOutcome {
    /// The box has the mode and message asked for.
    case applied
    /// The core could not make the draft (reported); the box is as it was.
    case failed
    /// The user has to check the files first, and a note in the box says so; the box is as it was.
    case needsCheck
    /// A later choice, Esc, Send, Undo or leaving came first; the box is as those left it.
    case superseded
}

/// The quick-reply box under a conversation, or the compose window that is
/// chosen in its place (`ReplyEditor`): opening it (`r`, `a`, `f`, the
/// idle row, a message's reply button), changing its mode or target, its
/// keys, Esc (keep as a draft), `⌘O` (full editor) and sending. The draft,
/// saving, sending and undo are the compose code (`ComposeModel`).
extension AppModel {
    /// "Reply to this message" of a pinned header.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - reader: The reader clicked in; `nil` for the active one.
    /// - Returns: The task.
    @discardableResult
    func startReplying(to id: UInt64, in reader: ReaderModel?) -> Task<Void, Never> {
        guard acceptsClick(in: reader ?? activeReader) else {
            return Task {}
        }
        // Taken at the click: another conversation may be shown when the task runs.
        let place: QuickReplyPlace? = quickReplyPlace(in: reader)
        return startOpeningEditor { Task { await openQuickReply(.reply, to: id, in: place) } }
    }

    /// Open the shown conversation's reply: in the quick reply's box, or in a
    /// compose window when that is chosen (`ReplyEditor`, `present`).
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
    ///   - place: Where it was asked for, with the message and the saved
    ///     reply it was asked for; `nil` for the active reader's
    ///     conversation now. Nothing opens once that reader shows another
    ///     one, once the box that was open there was closed (Esc) or
    ///     moved into a window, or once that message or reply is gone.
    public func openQuickReply(_ mode: QuickReplyMode?, to messageID: UInt64? = nil, in place: QuickReplyPlace? = nil) async {
        let reader: ReaderModel
        if let place {
            guard let origin = place.reader, isShown(origin), origin.state.row?.threadId == place.threadID,
                place.holdsReply, holdsMessage(messageID ?? place.target, in: origin), holdsSavedReply(of: place, in: origin)
            else {
                return
            }
            reader = origin
        } else {
            reader = activeReader
        }
        guard let row = reader.state.row, let target = messageID ?? place?.target ?? reader.replyTargetID else {
            return
        }
        // Without the place it was asked for in, a message must be one the
        // conversation is known to have; while it loads that is its row's.
        let isLoading: Bool = reader.state.messages.isEmpty
        if place == nil, let messageID, isLoading ? messageID != row.id : !holdsMessage(messageID, in: reader) {
            return
        }
        // Each saved reply of the conversation is tried once, newest first.
        var tried: Set<Int64> = []
        // Of several requests, the latest opens the box, whichever is read first.
        reader.quickReplyRequests += 1
        let request: Int = reader.quickReplyRequests
        let showsFocus: Bool = place?.showsFocus ?? reader.showsFocus
        // What the conversation was known not to have when this was asked for.
        let absentID: UInt64? = if let place { place.absentID } else { reader.absentID }
        let goneID: UInt64? = if let place { place.reply?.goneTargetID } else { reader.quickReply?.goneTargetID }
        let knownGone: Set<UInt64> = Set([absentID, goneID].compactMap { $0 })
        let isForward: Bool = mode == .forward
        // By its name Reply is not a request for the begun reply, which the box still resumes as it is.
        let asked: QuickReplyMode? = mode ?? (place?.isNamed == true ? .reply : nil)
        // The saved reply asked for: the one the idle row showed, or in a
        // window the one that goes on with what was asked for.
        let askedDraft: Int64? = place?.savedDraftID.flatMap { shown in
            repliesInWindow && drafts.contains { $0.id == shown }
                ? savedAnswerEntry(threadID: row.threadId, isForward: isForward)?.id : shown
        }
        /// Whether a box holds the reply asked for, when that was a saved one.
        func isAskedFor(_ quick: QuickReplyModel) -> Bool {
            guard let wanted = askedDraft else {
                return place?.showedNothing != true
            }
            return quick.compose.savedDraftID == wanted
        }
        /// The next saved reply to try; only the one asked for, when there was one.
        func nextEntry() -> DraftEntry? {
            if let wanted = askedDraft {
                return drafts.first { $0.id == wanted }
            }
            if place?.showedNothing == true {
                return nil
            }
            return repliesInWindow
                ? savedAnswerEntry(threadID: row.threadId, isForward: isForward)
                : savedQuickReplyEntry(threadID: row.threadId)
        }
        /// The message a box is to answer: the one asked for, else its own.
        func wantedTarget(_ quick: QuickReplyModel) -> UInt64 {
            messageID ?? (mode == nil && !showsFocus ? quick.pendingRetarget?.targetID ?? quick.targetID : target)
        }
        /// Whether a message was named, not only the conversation's reply.
        let asksForMessage: Bool = messageID != nil || mode != nil || showsFocus
        /// Show the window a saved reply is open in. It gets what was typed
        /// only when that reply was asked for as it is, or a forward of its message:
        /// for a new reply it can be to other people, for another message or a forward it is.
        func show(_ editor: ComposeModel) {
            let asksForOther: Bool = asksForMessage && editor.answeredMessage != target
            if asksForOther || !isAskedForAsItIs(editor, by: asked) {
                editors.opensAnother()
            }
            showAnswerInWindow(editor)
        }
        /// Whether this is still the reader's latest request and its
        /// conversation is still shown there.
        func isStillAsked() -> Bool {
            reader.quickReplyRequests == request && isShown(reader) && reader.state.row?.threadId == row.threadId
        }
        /// Whether this request may still put a box into the reader after
        /// a wait. A closed box that automatic restoration put there
        /// meanwhile is opened instead; an open one is being written. A
        /// closed box that holds nothing is not a reply: the idle field
        /// shows none, so its old mode and message are not taken up again.
        func mayInstall() async -> Bool {
            guard isStillAsked() else {
                return false
            }
            guard let appeared = reader.quickReply, appeared.threadID == row.threadId, appeared.isEditing,
                !appeared.isBlank
            else {
                return true
            }
            if !appeared.isOpen, isAskedFor(appeared) {
                await reopen(appeared, mode: mode, to: wantedTarget(appeared), knownGone: knownGone, asked: asked)
            }
            return false
        }
        if repliesInWindow {
            let saved: DraftEntry? = savedAnswer(threadID: row.threadId, isForward: isForward)
            // One in a window may not be saved, or not listed, yet.
            let shown: Set<UInt64> = Set(reader.state.messages.map(\.id) + [row.id, target])
            if askedDraft == nil || askedDraft != saved?.id,
                let editor = answerInWindow(among: shown, mode: mode ?? .reply, target: target)
            {
                show(editor)
                return
            }
            // The box holds the conversation's reply, or its forward; the saved other one goes on by itself.
            if let saved, let box = reader.quickReply, box.threadID == row.threadId, box.isEditing, !box.isBlank,
                (box.mode == .forward) != isForward
            {
                let answered: UInt64? = saved.forwardOf ?? saved.inReplyTo
                if asksForMessage && answered != target || !isAskedForAsItIs(saved, by: asked) {
                    editors.opensAnother()
                }
                await openBegunAnswer(saved.id) { isStillAsked() }
                return
            }
        }
        if let existing = reader.quickReply, existing.threadID == row.threadId, existing.isEditing, !existing.isBlank {
            await reopen(existing, mode: mode, to: wantedTarget(existing), knownGone: knownGone, asked: asked)
            return
        }
        while let entry = nextEntry(), tried.insert(entry.id).inserted {
            // The saved draft has one editor: where it is open already, that one is shown.
            if compose.isQueueing(entry.id) {
                return
            }
            if let editor = editor(ofDraft: entry.id) {
                show(editor)
                return
            }
            let outcome: QuickReplyRead = await restoreQuickReply(
                entry, threadID: row.threadId, newest: reader.newestMessageID ?? row.id)
            // The read may have waited: the reader may show another
            // conversation by now, or hold a reply begun meanwhile.
            guard await mayInstall() else {
                return
            }
            switch outcome {
            case .restored(let restored):
                reader.quickReply = restored
                await reopen(restored, mode: mode, to: wantedTarget(restored), knownGone: knownGone, asked: asked)
                return
            case .unavailable:
                // Opened elsewhere, or began to be queued, meanwhile.
                if compose.isQueueing(entry.id) {
                    return
                }
                if let editor = editor(ofDraft: entry.id) {
                    show(editor)
                    return
                }
                tried.formUnion(drafts.map(\.id))
            case .failed(let error):
                // The draft could not be read. While it is still listed
                // (not only as the newest) it is a reply of this
                // conversation, so no other one is started. Once it is
                // gone, another saved reply of the conversation is tried.
                await refreshDrafts()
                guard await mayInstall() else {
                    return
                }
                if drafts.contains(where: { $0.id == entry.id }) {
                    notice = "Could not open the draft: \(ErrorText.describe(error))"
                    return
                }
            }
        }
        // The saved reply asked for is gone: nothing else opens in its place.
        guard askedDraft == nil else {
            return
        }
        let newMode: QuickReplyMode = mode ?? .reply
        let read: Result<DraftInfo, Error> = await quickReplyDraft(newMode, to: target)
        let isAnswerable: Bool = await isStillAnswerable(target, in: reader, knownGone: knownGone)
        // Nothing waits between this and the box when it may be put there.
        guard isAnswerable, await mayInstall() else {
            return
        }
        let info: DraftInfo
        switch read {
        case .success(let made):
            info = made
        case .failure(let error):
            reportQuickReplyFailure(
                error, mode: newMode, target: target,
                place: QuickReplyPlace(reader: reader, threadID: row.threadId, absentID: absentID))
            return
        }
        let draft: ComposeDraft = QuickReplyModel.committingRecipients(
            ComposeDraft.answering(
                info, signature: signature(of: info.accountId, for: newMode.kind, originalApart: info.quoted != nil)))
        let model: ComposeModel = makeComposeModel(draft, focus: Self.composeFocus(for: newMode))
        let quick: QuickReplyModel = QuickReplyModel(
            compose: model, threadID: row.threadId, mode: newMode, targetID: target, newestID: reader.newestMessageID,
            original: info.markdown, userText: "", isOpen: true)
        guard !repliesInWindow else {
            // As a new box would, the window takes the place of a blank one.
            reader.quickReply = nil
            present(quick)
            return
        }
        reader.quickReply = quick
        expectKeyboard(of: quick)
    }

    /// Where a quick reply asked for now belongs (`QuickReplyPlace`).
    ///
    /// - Parameter reader: The reader clicked in; `nil` for the active one.
    /// - Returns: The place, or `nil` when the reader shows no conversation.
    public func quickReplyPlace(in reader: ReaderModel? = nil) -> QuickReplyPlace? {
        let clicked: ReaderModel = reader ?? activeReader
        return clicked.state.row.map { row in
            var place: QuickReplyPlace = QuickReplyPlace(
                reader: clicked, threadID: row.threadId, target: clicked.replyTargetID, absentID: clicked.absentID,
                showsFocus: clicked.showsFocus)
            switch currentReply(in: clicked) {
            case .written(let quick):
                place.reply = quick.press
                place.wasOpen = quick.isOpen
            case .saved(let entry):
                place.savedDraftID = entry.id
            case .nothing:
                place.showedNothing = true
            }
            return place
        }
    }

    /// The reply of a conversation: what its idle field shows is what a click on it opens.
    enum CurrentReply {
        /// One being written in the reader, open or closed.
        case written(QuickReplyModel)
        /// The newest saved one; a closed box that holds nothing does not hide it.
        case saved(DraftEntry)
        /// None.
        case nothing
    }

    /// The reply of the conversation a reader shows.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The reply.
    func currentReply(in reader: ReaderModel) -> CurrentReply {
        guard let row = reader.state.row else {
            return .nothing
        }
        if let quick = reader.quickReply, quick.threadID == row.threadId, quick.isEditing, quick.isOpen || quick.hasDraft {
            return .written(quick)
        }
        return savedQuickReplyEntry(threadID: row.threadId).map(CurrentReply.saved) ?? .nothing
    }

    /// What Reply, Reply all or Forward given now answers: the
    /// conversation of a reader, else the message selected in the list.
    ///
    /// - Parameter reader: The reader clicked in; `nil` for the active one.
    /// - Returns: What it answers.
    public func replyOrigin(in reader: ReaderModel? = nil) -> ReplyOrigin {
        if let place = quickReplyPlace(in: reader) {
            return .conversation(place)
        }
        // A child row selected in the list is a message of its own; the row is another one.
        let child: UInt64? = detached == nil ? list.selectedChildID : nil
        return (child ?? actionRow?.id).map(ReplyOrigin.message) ?? .nothing
    }

    /// Whether a message asked for is still in a reader's conversation.
    ///
    /// - Parameters:
    ///   - messageID: The message; `nil` when none was named.
    ///   - reader: The reader.
    /// - Returns: `false` once the loaded conversation no longer has it;
    ///   `true` for one it was opened on and could not show (`missingID`):
    ///   the core answers it, or says why it cannot.
    private func holdsMessage(_ messageID: UInt64?, in reader: ReaderModel) -> Bool {
        guard let messageID, messageID != reader.missingID, !reader.state.messages.isEmpty else {
            return true
        }
        return reader.state.messages.contains { $0.id == messageID }
    }

    /// Whether the saved reply a click was on can still be opened there:
    /// it is listed, and the reader holds no other reply by now.
    ///
    /// - Parameters:
    ///   - place: Where the click was.
    ///   - reader: Its reader.
    /// - Returns: `true` also when there was no saved reply, unless the
    ///   field was empty and shows one now.
    private func holdsSavedReply(of place: QuickReplyPlace, in reader: ReaderModel) -> Bool {
        let written: QuickReplyModel? = reader.quickReply.flatMap { $0.isEditing && !$0.isBlank ? $0 : nil }
        guard let wanted = place.savedDraftID else {
            // The field showed nothing: a reply restored into it since is
            // another one. A box opened there meanwhile is on screen.
            return !place.showedNothing || written?.isOpen != false
        }
        if let written {
            return written.compose.savedDraftID == wanted
        }
        return drafts.contains { $0.id == wanted }
    }

    /// Whether a reader is still one of the app's: the mailbox tab's, a
    /// mail tab's or a message window's.
    ///
    /// - Parameter candidate: The reader.
    /// - Returns: `false` once its tab or window closed.
    func isShown(_ candidate: ReaderModel) -> Bool {
        ([reader] + conversationTabs.map(\.reader)).contains { $0 === candidate }
    }

    /// Whether a saved reply restored for a conversation may still be put
    /// into a reader after a wait: the reader shows that conversation
    /// and holds no reply that is being written.
    ///
    /// - Parameters:
    ///   - reader: The reader.
    ///   - threadID: The conversation the reply is for.
    /// - Returns: `false` when the reader moved on or got another reply.
    func canInstallQuickReply(in reader: ReaderModel, threadID: Int64) -> Bool {
        isShown(reader) && reader.state.row?.threadId == threadID && !holdsReply(reader)
    }

    /// Whether a reader holds a reply being written; a closed box with
    /// nothing in it does not count.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: `false` when a saved reply may take the box's place.
    private func holdsReply(_ reader: ReaderModel) -> Bool {
        reader.quickReply.map { $0.isEditing && !$0.isBlank } ?? false
    }

    /// Open a quick reply being written, first switching it to another mode
    /// or message when asked, which gives it that answer's recipients. One that
    /// stays as it is gets what was typed only when it was asked for so: its
    /// recipients may have been changed by hand.
    ///
    /// - Parameters:
    ///   - quick: The quick reply.
    ///   - mode: The mode asked for; `nil` keeps its own.
    ///   - target: The message to answer.
    ///   - knownGone: What the conversation was known not to have when this
    ///     was asked for.
    ///   - asked: The mode that was chosen by its name, also when the reply
    ///     keeps its own; `nil` to resume it (`r`, a click on the idle field).
    private func reopen(
        _ quick: QuickReplyModel, mode: QuickReplyMode?, to target: UInt64, knownGone: Set<UInt64>, asked: QuickReplyMode?
    ) async {
        let staysAsItIs: Bool = mode.map { $0 == quick.mode && target == quick.targetID } ?? true
        switch await retargetQuickReply(
            quick, mode: mode ?? quick.pendingRetarget?.mode ?? quick.mode, to: target, knownGone: knownGone)
        {
        case .applied where quick.targetID == target:
            if staysAsItIs, !isAskedForAsItIs(quick.compose, by: asked) {
                editors.opensAnother()
            }
            present(quick)
        case .applied, .failed:
            // The box answers another message than the one asked for: it
            // stays as it is, and gets nothing of what was typed.
            return
        case .needsCheck:
            // It opens as it is: the note about the files is in it.
            editors.opensAnother()
            present(quick)
        case .superseded:
            // Esc closed the box meanwhile, or a later request opens it.
            return
        }
    }

    /// The box an action belongs to: the one it was used in while that
    /// was not closed since, else the active reader's open one.
    ///
    /// - Parameter pressed: The box as it was when its control was used;
    ///   `nil` for the active reader's box now.
    /// - Returns: The box, or `nil` when it is closed or was closed since.
    private func openBox(_ pressed: QuickReplyPress?) -> QuickReplyModel? {
        guard let press = pressed ?? activeReader.quickReply?.press, press.isCurrent else {
            return nil
        }
        return press.quick
    }

    /// The reader that shows a quick reply under its own conversation.
    ///
    /// - Parameter quick: The quick reply.
    /// - Returns: The reader, or `nil` when no reader holds the box or
    ///   the one that does shows another conversation.
    func reader(holding quick: QuickReplyModel) -> ReaderModel? {
        ([reader] + conversationTabs.map(\.reader)).first { $0.quickReply === quick && $0.state.row?.threadId == quick.threadID }
    }

    /// Restore a conversation's saved quick-reply draft into a closed box,
    /// so its idle field shows the draft (mode icon, first line, "Draft").
    /// Nothing happens when the reader already has a reply being written or
    /// the conversation has no saved draft.
    ///
    /// - Parameter reader: The reader showing the conversation.
    public func loadSavedQuickReply(in reader: ReaderModel) async {
        guard let row = reader.state.row, !holdsReply(reader),
            let entry = savedQuickReplyEntry(threadID: row.threadId), !compose.isQueueing(entry.id),
            editor(ofDraft: entry.id) == nil
        else {
            return
        }
        guard
            case .restored(let restored) = await restoreQuickReply(
                entry, threadID: row.threadId, newest: reader.newestMessageID ?? row.id),
            canInstallQuickReply(in: reader, threadID: row.threadId),
            // A newer reply was saved while this one was read (the view
            // then cancels this and restores that one): the older one
            // would take its place.
            !Task.isCancelled, savedQuickReplyEntry(threadID: row.threadId)?.id == entry.id
        else {
            return
        }
        reader.quickReply = restored
    }

    /// The saved draft that belongs to a conversation's quick reply: a reply
    /// to one of its messages, or a forward started from its quick reply.
    /// When they are written in windows there can be both: the reply is the one.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The newest such draft, or `nil`.
    func savedQuickReplyEntry(threadID: Int64) -> DraftEntry? {
        if repliesInWindow, let reply = savedAnswer(threadID: threadID, isForward: false) {
            return reply
        }
        return drafts.first { $0.replyThreadId == threadID || $0.forwardThreadId == threadID }
    }

    /// Switch the open quick reply's mode (the mode menu): recipients and
    /// subject come from the core's draft for that mode. When the message
    /// answered leaves the conversation while that is read, the box keeps
    /// its mode, recipients and subject; one that was known to be gone when
    /// the mode was chosen is answered in the new mode.
    ///
    /// - Parameters:
    ///   - mode: The new mode.
    ///   - pressed: The box the menu belongs to; `nil` for the active reader's.
    ///     Nothing changes once that box was closed.
    public func setQuickReplyMode(_ mode: QuickReplyMode, of pressed: QuickReplyPress? = nil) async {
        guard let press = pressed ?? activeReader.quickReply?.press, let quick = openBox(press) else {
            return
        }
        // Choosing the mode shown counts too: it drops a change still being read.
        _ = await retargetQuickReply(
            quick, mode: mode, to: quick.pendingRetarget?.targetID ?? quick.targetID,
            knownGone: Set([press.goneTargetID].compactMap { $0 }))
    }

    /// Choose a mode in the mode menu (a click, or Return on the highlighted
    /// row): the menu closes and the box switches to it.
    ///
    /// - Parameters:
    ///   - mode: The mode; `nil` chooses the highlighted row.
    ///   - pressed: The box the menu belongs to; `nil` for the active reader's.
    ///     Nothing changes once that box was closed.
    public func chooseQuickReplyMode(_ mode: QuickReplyMode? = nil, of pressed: QuickReplyPress? = nil) async {
        guard let press = pressed ?? activeReader.quickReply?.press, let quick = openBox(press),
            let chosen = mode ?? quick.modeMenu?.highlighted
        else {
            return
        }
        quick.closeModeMenu()
        await setQuickReplyMode(chosen, of: press)
    }

    /// "Reply to the latest instead": answer the message that was the
    /// newest at the click, with its recipients. Its recipients stay out
    /// once the conversation no longer has it, or is not known, also when
    /// that happens while its draft is read. While the conversation is
    /// loaded again the choice waits for that.
    ///
    /// - Parameter pressed: The box the row belongs to; `nil` for the active reader's.
    public func replyToLatestInstead(of pressed: QuickReplyPress? = nil) async {
        guard let press = pressed ?? activeReader.quickReply?.press, let quick = openBox(press),
            let latest = press.newestID, latest != quick.targetID, let reader = reader(holding: quick),
            reader.isLoading || shows(reader, latest)
        else {
            return
        }
        _ = await retargetQuickReply(
            quick, mode: quick.pendingRetarget?.mode ?? quick.mode, to: latest, needsShown: true,
            knownGone: Set([press.goneTargetID].compactMap { $0 }))
    }

    /// Whether a reader knows its whole conversation and a message is in it.
    ///
    /// - Parameters:
    ///   - reader: The reader.
    ///   - messageID: The message.
    /// - Returns: `false` also while the conversation loads or could not be read.
    private func shows(_ reader: ReaderModel, _ messageID: UInt64) -> Bool {
        reader.newestMessageID != nil && reader.state.messages.contains { $0.id == messageID }
    }

    /// Send the open quick reply as compose sends (the quote included, and
    /// the signature while "Add signature" is ticked; undo bar, delivery); the box goes back to the idle row.
    /// Without any recipient nothing is sent: the box stays open in its
    /// "Add a recipient" state with the caret in the address input.
    ///
    /// - Parameter pressed: The box Send was pressed in, taken before
    ///   any wait, so that another tab coming forward meanwhile does not
    ///   change what is sent; `nil` for the active reader's box now.
    public func sendQuickReply(_ pressed: QuickReplyPress? = nil) async {
        // The envelope is the one shown at the press, taken with the box.
        let press: QuickReplyPress? = pressed ?? activeReader.quickReply?.press
        // Only an open box that a reader still shows under its own
        // conversation is sent, and not while a change of its mode or
        // message is read: it would go to the recipients shown before,
        // not to those asked for. Send is pressed again once they show.
        guard let press, let quick = openBox(press), quick.pendingRetarget == nil, reader(holding: quick) != nil else {
            return
        }
        if await quick.compose.send(pressed: press.send) != nil {
            quick.close()
        } else if quick.compose.needsRecipient {
            quick.requestRecipientFocus()
        } else if let problem = quick.compose.sendError {
            // The box has no line of its own for it. The notice goes with
            // the problem: at the next Send, or once it is solved.
            let failure: UUID = UUID()
            report(problem, about: failure)
            quick.compose.onSendErrorEnded = { [weak self] in
                self?.withdrawNotice(about: failure)
            }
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
        // The Retry of a failed Trash goes with the open box.
        quick.compose.noteLeft()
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
    ///
    /// - Parameter pressed: The box Trash was pressed in, taken before
    ///   any wait; `nil` for the active reader's box now.
    public func discardQuickReply(_ pressed: QuickReplyPress? = nil) async {
        guard let quick = openBox(pressed), reader(holding: quick) != nil else {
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
        editors.moves(quick.compose.id)
        reader.quickReply = nil
        // The compose window shows the whole text: the attachment check reads all of it.
        quick.compose.attachmentWarning.ownText = nil
        quick.compose.templates.fillsLater = true
        openNow { compose.open(quick.compose) }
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
        case .deleteBackward, .recipient:
            return false
        case .fullEditor:
            openQuickReplyInFullEditor()
            return true
        case .compose(.send):
            // The box is taken now: the task may run after another tab came forward.
            let press: QuickReplyPress = quick.press
            Task { await sendQuickReply(press) }
            return true
        case .compose(.toggleEncryption):
            guard quick.compose.encryptionLock != nil else {
                return false
            }
            Task { await quick.toggleEncryption() }
            return true
        case .compose(let composeKey):
            let outcome: ComposeKeyOutcome = quick.compose.handle(composeKey)
            // Return in the From menu may have switched the account and its signature.
            quick.syncTail()
            switch outcome {
            case .handled:
                return true
            case .ignored:
                guard composeKey == .escape, !quick.compose.vim.usesEscape else {
                    return false
                }
                // Vim mode has nothing left to end: Esc closes the box, as without it.
                closeQuickReply()
                return true
            case .close:
                closeQuickReply()
                return true
            }
        }
    }

    /// Whether the box takes typing keys now: it is open and neither the
    /// search field nor the find field has the keyboard.
    public var quickReplyOwnsTyping: Bool {
        activeReader.quickReply?.isOpen == true && !searchFieldFocused && !findOwnsTyping
    }

    /// Whether recipients of the open quick reply are being dragged.
    var isDraggingRecipients: Bool {
        activeReader.quickReply?.compose.recipientDrag != nil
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

    /// Whether a quick reply's recipients may change: it is being
    /// written, and no Send (its attachment check included), Trash or
    /// Undo of Cancel is at work on it.
    ///
    /// - Parameter quick: The quick reply.
    /// - Returns: `false` while what the box shows is being used.
    private func canRetarget(_ quick: QuickReplyModel) -> Bool {
        quick.isEditing && !quick.compose.isDiscarding && !quick.compose.attachmentWarning.isChecking
            && !quick.compose.encryption.isChecking
            && quick.compose.savedDraftID.map(compose.isQueueing) != true
    }

    /// Switch a quick reply to a mode and message, with the core's draft
    /// for them. Only the latest choice is applied, and only to a box
    /// that is still written under its conversation: an older one that
    /// is read late would put its recipients and original under newer
    /// text. Choosing what the box shows drops a change being read. When
    /// the message left the conversation meanwhile, the box stays as it is;
    /// the link then takes only the mode of a change it took over.
    ///
    /// - Parameters:
    ///   - quick: The quick reply.
    ///   - mode: The mode.
    ///   - target: The message answered.
    ///   - needsShown: Whether the conversation must still show it once its
    ///     draft was read; a change that takes over the message of one
    ///     being read takes this over too.
    ///   - knownGone: What the conversation was known not to have when this
    ///     was asked for: that is answered all the same.
    /// - Returns: What became of it.
    private func retargetQuickReply(
        _ quick: QuickReplyModel, mode: QuickReplyMode, to target: UInt64, needsShown: Bool = false,
        knownGone: Set<UInt64>
    ) async -> RetargetOutcome {
        guard let reader = reader(holding: quick), canRetarget(quick) else {
            return .superseded
        }
        if mode == quick.mode, target == quick.targetID {
            quick.cancelRetarget()
            return .applied
        }
        let pending: QuickReplyModel.PendingRetarget? = quick.pendingRetarget
        let needsShown: Bool = needsShown || (pending?.targetID == target && pending?.needsShown == true)
        let request: UUID = quick.beginRetarget(mode: mode, targetID: target, needsShown: needsShown)
        let conversation: Int64 = quick.threadID
        let read: Result<DraftInfo, Error> = await quickReplyDraft(mode, to: target)
        let originalFiles: OriginalFiles = await self.originalFiles(of: quick)
        // The reader may not know yet what the store has. That holds for the
        // message the box answers already too: another mode takes its
        // recipients in place of those shown.
        let isAnswerable: Bool
        if needsShown, target != quick.targetID {
            isAnswerable = await isStoredOnceLoaded(target, for: quick)
        } else {
            isAnswerable = await isStillAnswerable(target, in: reader, knownGone: knownGone)
        }
        guard quick.endRetarget(request), let holder = self.reader(holding: quick), canRetarget(quick) else {
            return .superseded
        }
        // Asked for in a conversation that became part of another one
        // meanwhile, it is asked for again there.
        let isThere: Bool = isAnswerable && quick.threadID == conversation && shows(holder, target)
        if needsShown, target != quick.targetID, !isThere {
            return await retargetQuickReply(quick, mode: mode, to: quick.targetID, knownGone: knownGone)
        }
        guard isAnswerable else {
            return .superseded
        }
        quick.recognizeOriginalFiles(originalFiles)
        var outcome: Result<DraftInfo, Error> = read
        if quick.exposesOriginalFilesElsewhere, case .success = read {
            if quick.carriesUnknownFiles {
                if case .failure(let error) = originalFiles.known {
                    outcome = .failure(error)
                }
            } else if !quick.approvesFiles(in: mode, to: target) {
                return .needsCheck
            }
        }
        switch outcome {
        case .success(let info):
            quick.retarget(info, mode: mode, targetID: target)
            return .applied
        case .failure(let error):
            reportQuickReplyFailure(
                error, mode: mode, target: target,
                place: QuickReplyPlace(reader: reader, threadID: quick.threadID, absentID: knownGone.contains(target) ? target : nil))
            return .failed
        }
    }

    /// Whether the store has a message in a quick reply's conversation,
    /// asked once the reader shows that: one that is loaded again tells
    /// nothing about its messages until it is.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - quick: The quick reply.
    /// - Returns: `false` also when that cannot be told, or no reader holds
    ///   the quick reply any more; the reader is not loading then.
    private func isStoredOnceLoaded(_ messageID: UInt64, for quick: QuickReplyModel) async -> Bool {
        var isThere: Bool = false
        repeat {
            guard let reader = reader(holding: quick) else {
                return false
            }
            await reader.finishedLoading()
            isThere = await isStored(messageID, in: reader) == true
        } while reader(holding: quick)?.isLoading == true
        return isThere
    }

    /// Whether the store has a message in an open conversation now, also
    /// while that loads. The reader may not know yet; when it does not, it
    /// is brought up to date.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - reader: The reader that shows the conversation.
    /// - Returns: `nil` when that cannot be told: the conversation cannot
    ///   be read, has no messages any more, or is not shown.
    private func isStored(_ messageID: UInt64, in reader: ReaderModel) async -> Bool? {
        let service: MailService = self.service
        while let row = reader.knownRow {
            let query: ConversationQuery = reader.query(for: row)
            let answer: ConversationQuery.Answer? = await Background.value { try? query.read(service) }
            // The answer is for this row, opened from there: another one may be shown by now.
            guard let now = reader.knownRow, reader.query(for: now) == query else {
                continue
            }
            guard let answer, !answer.messages.isEmpty else {
                return nil
            }
            reader.decideMailbox(answer)
            let isThere: Bool = answer.messages.contains { $0.id == messageID }
            if !isThere, holdsMessage(messageID, in: reader) {
                Task { await refreshConversation(in: reader) }
            }
            return isThere
        }
        return nil
    }

    /// Whether a reply asked for a message may still answer it, once its
    /// draft was read: the message did not leave the conversation meanwhile.
    /// The store is asked also while the conversation loads.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - reader: The reader it was asked for in.
    ///   - knownGone: What the conversation was known not to have when the
    ///     reply was asked for: that was asked for all the same.
    /// - Returns: `true` also when neither the store nor the reader can say.
    private func isStillAnswerable(_ messageID: UInt64, in reader: ReaderModel, knownGone: Set<UInt64>) async -> Bool {
        if knownGone.contains(messageID), reader.lacks(messageID) {
            return true
        }
        return await isStored(messageID, in: reader) ?? !reader.lacks(messageID)
    }

    /// Read the core's reply or forward draft off the main thread.
    ///
    /// - Parameters:
    ///   - mode: The mode.
    ///   - target: The message answered.
    /// - Returns: The draft, or why the core failed.
    private func quickReplyDraft(_ mode: QuickReplyMode, to target: UInt64) async -> Result<DraftInfo, Error> {
        let service: MailService = self.service
        do {
            switch mode {
            case .reply:
                return .success(try await Background.run { try service.replyDraft(messageId: target, replyAll: false) })
            case .replyAll:
                return .success(try await Background.run { try service.replyDraft(messageId: target, replyAll: true) })
            case .forward:
                return .success(try await Background.run { try service.forwardDraft(messageId: target) })
            }
        } catch {
            return .failure(error)
        }
    }

    /// Ask the core which files of a quick reply came with an original.
    ///
    /// - Parameter quick: The quick reply.
    /// - Returns: The files, as far as they were not known.
    private func originalFiles(of quick: QuickReplyModel) async -> OriginalFiles {
        let target: UInt64 = quick.targetID
        let leftOf: UInt64? = quick.compose.filesLeftOf
        let isMarked: Bool = quick.compose.draft.mayHoldOriginal
        let known: Result<[DraftFile], Error>? = quick.hasUnknownFiles ? await knownFiles(of: quick) : nil
        // They can have come with a forward before, which has all of them.
        let left: EncryptedOriginal? = isMarked ? await encryptedOriginal(of: leftOf ?? target, kind: .forward) : nil
        return OriginalFiles(known: known, left: left?.attachments, leftOf: leftOf)
    }

    /// Ask the core for the files that come with what a quick reply answers
    /// now, in its present mode.
    ///
    /// - Parameter quick: The quick reply.
    /// - Returns: The files of the core's draft and, when the box carries an
    ///   encrypted original, of that; or why either cannot be read.
    private func knownFiles(of quick: QuickReplyModel) async -> Result<[DraftFile], Error> {
        let service: MailService = self.service
        let target: UInt64 = quick.targetID
        let kind: AnswerKind = quick.mode.answerKind
        let carriesEncrypted: Bool = quick.compose.sendsEncryptedOriginal
        do {
            let fresh: DraftInfo = try await quickReplyDraft(quick.mode, to: target).get()
            guard carriesEncrypted else {
                return .success(fresh.attachments)
            }
            let original: EncryptedOriginal? = try await Background.run {
                try service.encryptedOriginal(messageId: target, kind: kind)
            }
            guard let original else {
                return .failure(RimuError.NotFound(message: "the message can't be decrypted"))
            }
            return .success(fresh.attachments + original.attachments)
        } catch {
            return .failure(error)
        }
    }

    /// Ask the core, off the main thread, for what an answer to encrypted mail leaves out.
    ///
    /// - Parameters:
    ///   - target: The message answered.
    ///   - kind: How it is answered.
    /// - Returns: The original, or `nil` when there is none or it cannot be read.
    private func encryptedOriginal(of target: UInt64, kind: AnswerKind) async -> EncryptedOriginal? {
        let service: MailService = self.service
        return (try? await Background.run { try service.encryptedOriginal(messageId: target, kind: kind) }) ?? nil
    }

    /// Say that the core could not make a reply (the usual notice) or a
    /// forward (the "Couldn't start forwarding" toast, whose Retry works
    /// only while the reader it was asked in is in front and shows the
    /// same conversation).
    ///
    /// - Parameters:
    ///   - error: Why.
    ///   - mode: The mode.
    ///   - target: The message answered.
    ///   - place: Where it was asked for.
    private func reportQuickReplyFailure(_ error: Error, mode: QuickReplyMode, target: UInt64, place: QuickReplyPlace) {
        switch mode {
        case .reply, .replyAll:
            notice = "Could not start the reply: \(ErrorText.describe(error))"
        case .forward:
            showErrorToast(.forwardNotStarted) { [weak self] in
                guard let self, let reader = place.reader, self.activeReader === reader else {
                    return
                }
                await self.openQuickReply(.forward, to: target, in: place)
            }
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
    /// - Returns: The quick reply; `.unavailable` when the draft is open
    ///   in another editor, being queued or kept changing while it was
    ///   read; `.failed` when it could not be read.
    private func restoreQuickReply(_ entry: DraftEntry, threadID: Int64, newest: UInt64) async -> QuickReplyRead {
        // What was read is of use only if nothing wrote, deleted or queued
        // the draft meanwhile: else it is read again, and a draft that is
        // gone by then is not restored.
        for _ in 0..<4 {
            let changesBefore: Int = compose.timesChanged(entry.id)
            let outcome: QuickReplyRead = await readQuickReply(entry, threadID: threadID, newest: newest)
            switch outcome {
            case .restored, .failed:
                return outcome
            case .unavailable:
                if compose.timesChanged(entry.id) == changesBefore {
                    return outcome
                }
            }
        }
        return .unavailable
    }

    /// One attempt of `restoreQuickReply`.
    ///
    /// - Parameters:
    ///   - entry: The saved draft.
    ///   - threadID: The conversation.
    ///   - newest: The conversation's newest message.
    /// - Returns: The quick reply; `.unavailable` when the draft changed
    ///   while it was read, or is open or being queued; `.failed` when
    ///   the draft or its mark could not be read.
    private func readQuickReply(_ entry: DraftEntry, threadID: Int64, newest: UInt64) async -> QuickReplyRead {
        let service: MailService = self.service
        let draftID: Int64 = entry.id
        // An editor whose first save made this draft gets its id first,
        // and a box that is closing on the draft writes its last text.
        await compose.firstSavesFinished()
        await compose.closingFinished(ofDraft: draftID)
        let changesBefore: Int = compose.timesChanged(draftID)
        // Whether the draft is a message out of the Outbox is read with
        // it: such a draft stays one with nothing typed in it, so a
        // draft whose answer is not known is not restored at all.
        guard !compose.isQueueing(draftID), editor(ofDraft: draftID) == nil else {
            return .unavailable
        }
        let info: DraftInfo
        let cancelled: Bool
        do {
            (info, cancelled) = try await Background.run {
                (try service.loadDraft(draftId: draftID), try service.draftIsCancelledMessage(draftId: draftID))
            }
        } catch {
            return .failed(error)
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
        // An encrypted original the user put in: its files are not the user's own.
        let carriesEncrypted: Bool = info.answersEncrypted && info.quoted != nil
        let included: EncryptedOriginal? =
            carriesEncrypted ? await encryptedOriginal(of: target, kind: mode.answerKind) : nil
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
            return .unavailable
        }
        let model: ComposeModel = makeComposeModel(saved, focus: .body, savedDraftID: draftID)
        model.isCancelledMessage = cancelled
        model.storedForwardLink = ForwardLink(draftID: draftID, messageID: entry.forwardOf)
        if let included {
            model.recognizeIncludedOriginal(included)
        }
        if let fresh, user != nil {
            // Untouched means "as a new box would start", not "as it was saved":
            // a draft restored with nothing of the user's is deleted on close.
            model.startsFresh(
                with: Self.savedStart(
                    fresh, signature: signature(of: info.accountId, for: mode.kind, originalApart: fresh.quoted != nil),
                    addsSignature: accountSigns,
                    saved: model.draft))
        }
        return .restored(
            QuickReplyModel(
                compose: model, threadID: threadID, mode: mode, targetID: target, newestID: newest,
                original: original ?? "", userText: user ?? info.markdown, isOpen: false, hasTail: user != nil,
                coreAttachmentIDs: QuickReplyModel.originalAttachments(
                    among: model.draft.attachments, from: fresh?.attachments ?? []),
                hasUnknownFiles: fresh == nil || (carriesEncrypted && included == nil)))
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
