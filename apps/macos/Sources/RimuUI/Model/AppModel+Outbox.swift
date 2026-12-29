import Foundation
import RimuCore

/// The Outbox: the sidebar row, the list's keys, Retry / Edit / Cancel,
/// and the offline wording.
extension AppModel {
    /// Whether the sidebar shows the Outbox row: while messages wait, or while it is selected.
    public var showsOutboxRow: Bool {
        outbox.waitingCount > 0 || sidebar.selection == .outbox
    }

    /// Whether the app is offline: the last sync round could not reach a
    /// server, or a delivery pass could not.
    public var isOffline: Bool {
        if let snapshot = outbox.snapshot {
            return snapshot.offline
        }
        if case .failed(.offline) = sync.status {
            return true
        }
        return !delivery.offlineAccounts.isEmpty
    }

    /// The status line at the bottom of the sidebar: the sync status, or
    /// "Offline · N waiting to send" while offline with mail waiting.
    public var statusLineText: String {
        let status: SyncStatus = statusLineStatus
        let base: String = sync.progress.statusText(for: status)
        return OutboxPresentation.statusLineText(status: status, base: base, waiting: outbox.waitingCount)
    }

    /// The status the sidebar line shows: the sync status, or offline when
    /// only a delivery pass found the network gone (no sync problem shown).
    public var statusLineStatus: SyncStatus {
        switch sync.status {
        case .failed, .syncing:
            return sync.status
        case .idle:
            return isOffline ? .failed(.offline) : sync.status
        }
    }

    /// The phase of a waiting message now.
    ///
    /// - Parameter entry: The entry.
    /// - Returns: The phase.
    public func outboxPhase(_ entry: OutboxEntry) -> OutboxPhase {
        if let phase = outbox.snapshot?.phases[entry.id] {
            return phase
        }
        let host: String? = activityServerCache[entry.accountId].flatMap { $0 }.flatMap { ActivityEvents.host($0.smtpHost) }
        return OutboxPresentation.phase(
            entry, now: Int64(Date().timeIntervalSince1970), offline: isOffline,
            passRunning: delivery.running.contains(entry.accountId), host: host)
    }

    /// Commands in the Outbox list: `j`/`k` move, `#` cancels, the mail
    /// actions and conversation keys do nothing; the rest behave as anywhere.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - id: The message that was selected when it was given. One that has
    ///     left the Outbox since is not replaced by the one selected now.
    /// - Returns: `true` when the Outbox handled it.
    func performInOutbox(_ command: MailCommand, on id: Int64?) async -> Bool {
        switch command {
        case .next:
            outbox.move(1)
            return true
        case .previous:
            outbox.move(-1)
            return true
        case .trash:
            if let id {
                await cancelOutgoing(id)
            }
            return true
        case .archive, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead, .reply, .replyAll, .forward, .nextInThread,
            .previousInThread, .lastInThread, .firstInThread, .openInNewTab, .openInNewWindow, .openConversation, .toggleSelection, .extendSelectionDown, .extendSelectionUp,
            .selectAll, .move, .label, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders, .showRawMessage,
            .saveAllAttachments, .findInMessage, .findNextMatch, .findPreviousMatch:
            return true
        case .focusSearch, .clearSearch, .undo, .sync, .compose, .openCommandPalette, .addAccount, .closeTab, .goToInbox,
            .showActivity, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments:
            return false
        }
    }

    /// Retry: make the message due at once, then deliver its account now;
    /// the Outbox and the open conversations' outgoing rows follow. A
    /// message that could not be signed has the keys and certificates
    /// read again first, so what was added or replaced since launch is used.
    ///
    /// - Parameter id: The outbox id.
    public func retryOutgoing(_ id: Int64) async {
        guard let entry = outbox.entries.first(where: { $0.id == id }) else {
            return
        }
        if entry.error.flatMap(OutboxPresentation.couldNotSignReason) != nil {
            await rereadCredentials()
        }
        let service: MailService = self.service
        do {
            _ = try await Background.run { try service.retrySend(outboxId: id) }
            delivery.deliver(entry.accountId)
            await outbox.refresh()
            await reloadOutgoingRows()
        } catch {
            notice = "Could not retry: \(ErrorText.describe(error))"
        }
    }

    /// "Send Now" on a scheduled message: it is due at once and a delivery pass starts.
    ///
    /// - Parameter id: The outbox id.
    public func sendOutgoingNow(_ id: Int64) async {
        guard let entry = outbox.entries.first(where: { $0.id == id }) else {
            return
        }
        let service: MailService = self.service
        do {
            _ = try await Background.run { try service.sendNow(outboxId: id) }
            delivery.deliver(entry.accountId)
            await outbox.refresh()
            await reloadOutgoingRows()
            await armDueTimer()
        } catch {
            notice = "Send Now failed: \(ErrorText.describe(error))"
        }
    }

    /// Show that a "Send Later" was taken back: the message is a saved draft
    /// again (`askToTakeBack`), which opens in a compose window.
    ///
    /// - Parameter answer: What the core said.
    /// - Returns: Whether it was taken back and its draft could be opened;
    ///   a notice says why not.
    func showScheduledSendUndone(answer: TimedUndoAnswer) async -> Bool {
        await outbox.refresh()
        await refreshLive()
        let isTakenBack: Bool
        switch answer {
        case .draft(let taken?):
            isTakenBack = await openTakenBack(taken)
            await refreshDrafts()
        case .draft(nil), .cancelled, .reopened, .batch, .notAsked:
            notice = Self.alreadyOnItsWay
            isTakenBack = false
        case .failed(let reason):
            notice = "Could not take the message back: \(reason)"
            isTakenBack = false
        }
        await reloadOutgoingRows()
        await armDueTimer()
        return isTakenBack
    }

    /// Edit: take the message out of the queue and open it in compose.
    ///
    /// - Parameter id: The outbox id.
    public func editOutgoing(_ id: Int64) async {
        let taking: UUID = workUnderWay.begin(accountOfOutgoing(id))
        defer { workUnderWay.end(taking) }
        await openingEditor {
            if await takeOutOfQueue(id, opens: true) != nil {
                await refreshDrafts()
            }
        }
    }

    /// Carry out a link of the strip over a waiting message.
    ///
    /// - Parameters:
    ///   - link: The link.
    ///   - id: The outbox id.
    /// - Returns: The task.
    @discardableResult
    func startStatusLink(_ link: SendStatusLink, for id: Int64) -> Task<Void, Never> {
        guard acceptsClick(in: mainWindow) else {
            return Task {}
        }
        switch link {
        case .retry:
            return Task { await retryOutgoing(id) }
        case .sendNow:
            return Task { await sendOutgoingNow(id) }
        case .edit:
            return startOpeningEditor { Task { await editOutgoing(id) } }
        case .cancel:
            return startCancellingOutgoing(id)
        }
    }

    /// Cancel: take the message back to Drafts, with the undo bar "Moved to Drafts".
    ///
    /// - Parameter id: The outbox id.
    public func cancelOutgoing(_ id: Int64) async {
        await cancelInOutbox(id)
        if !outbox.entries.contains(where: { $0.id == id }) {
            runningTurn?.arrive()
        }
    }

    /// Carry out `cancelOutgoing` from a click: commands given from now on
    /// wait until the message has left the Outbox.
    ///
    /// - Parameter id: The outbox id.
    /// - Returns: The task.
    @discardableResult
    func startCancellingOutgoing(_ id: Int64) -> Task<Void, Never> {
        startChanging(.rows([])) { await self.cancelOutgoing(id) }
    }

    /// Take a message out of the Outbox into Drafts, and offer Undo.
    ///
    /// - Parameter id: The outbox id.
    private func cancelInOutbox(_ id: Int64) async {
        guard let entry = outbox.entries.first(where: { $0.id == id }) else {
            return
        }
        let taking: UUID = workUnderWay.begin(entry.accountId)
        defer { workUnderWay.end(taking) }
        guard let draftID = await takeOutOfQueue(id, opens: false) else {
            return
        }
        defer { takenBack[draftID] = nil }
        await refreshDrafts()
        // The draft was listed before this (`refreshLive`): it may have
        // been opened and sent or discarded since, and then there is
        // nothing for Undo to queue.
        guard !compose.isGone(draftID), drafts.contains(where: { $0.id == draftID }) else {
            return
        }
        offerCancelUndo(draftID: draftID, accountID: entry.accountId)
    }

    /// Offer Undo of Cancel on the bar.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft the message became.
    ///   - accountID: Its account.
    ///   - label: What the bar says; when an Undo did not work, why. The
    ///     bar shows an offer before a notice, and the reason goes with it.
    private func offerCancelUndo(draftID: Int64, accountID: Int64, label: String = "Moved to Drafts") {
        undo.present(
            UndoOffer(
                kind: .outgoingCancelled(draftID: draftID, accountID: accountID), label: label, accountID: accountID))
    }

    /// The account of a waiting message.
    ///
    /// - Parameter id: The outbox id.
    /// - Returns: The account; `nil` when the Outbox does not list it.
    func accountOfOutgoing(_ id: Int64) -> Int64? {
        outbox.entries.first { $0.id == id }?.accountId
    }

    /// Open the compose window of a waiting message that was taken back,
    /// from what the core returned: it is not read again. One that was sent
    /// again or thrown away since has nothing to open.
    ///
    /// - Parameter taken: The saved draft.
    /// - Returns: `false` when it could not be opened; a notice says why.
    private func openTakenBack(_ taken: TakenBack) async -> Bool {
        guard !compose.isGone(taken.draftId) else {
            return true
        }
        guard let editor = makeEditor(of: taken) else {
            return await openSavedDraft(taken.draftId)
        }
        noteWritten(editor)
        compose.open(editor)
        return true
    }

    /// Turn a waiting message into a saved draft (off the main thread) and
    /// read the Outbox, the list and the open conversations again. The draft
    /// has an editor before anything else is waited for, when it is to be
    /// opened, or when its account is being removed (`noteWritten`). Else what
    /// the core returned is held (`takenBack`) until the caller has listed it,
    /// since the removal may begin meanwhile.
    ///
    /// - Parameters:
    ///   - id: The outbox id.
    ///   - opens: Whether its compose window opens.
    /// - Returns: The saved draft's id, or `nil` when it was already gone (with a notice on failure).
    private func takeOutOfQueue(_ id: Int64, opens: Bool) async -> Int64? {
        let service: MailService = self.service
        do {
            let taken: TakenBack? = try await Background.run { try service.outgoingToDraft(outboxId: id) }
            if let taken, opens {
                _ = await openTakenBack(taken)
            } else if let taken {
                takenBack[taken.draftId] = taken
                holdTakenBack(of: taken.draft.accountId)
            }
            await outbox.refresh()
            // Its row leaves its conversation; the list row goes back.
            await refreshLive()
            return taken?.draftId
        } catch {
            notice = "Could not take the message back: \(ErrorText.describe(error))"
            return nil
        }
    }

    /// Undo of Cancel: queue the draft again (with its undo-send delay; no
    /// new undo offer), deliver its account once that delay has passed, and
    /// read the Outbox, the drafts, the list and the open conversations
    /// again (its row comes back). The core queues it to be signed as it
    /// was before Cancel, not as the account's setting and the keys say
    /// now: a message that was to be signed never comes back unsigned, and
    /// one that can no longer be signed stops as "could not sign".
    ///
    /// Every editor on that draft (a compose window, a quick reply's
    /// box, or one that closed a moment ago with its last save still on
    /// its way) first writes what it holds and is held, so the message
    /// is the draft as the user left it and no editor saves or sends it
    /// meanwhile. When one of them cannot save, or is still being given a
    /// file, an image or a template, nothing is queued: the
    /// editors and the saved draft stay as they are and the offer comes
    /// back with the reason, to try again. The core then reads the saved draft itself
    /// and queues that version only. Once it is queued the editors are
    /// done (a window closes, a quick reply's box goes), so none of them
    /// can queue the message a second time; and while Undo runs the draft
    /// is marked as being queued, so no new editor opens on it. A saved
    /// draft has one editor (`openSavedDraft`); should two hold different
    /// unsaved text all the same, nothing is saved or queued. The account that delivers
    /// is the one the queued message belongs to, which is another than
    /// the offer's when the draft was moved to another account.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft.
    ///   - accountID: Its account when it was cancelled.
    /// - Returns: Whether it is queued again; the bar or a notice says why not.
    func sendCancelledAgain(draftID: Int64, accountID: Int64) async -> Bool {
        // From here to the end this Undo owns the draft: no new editor
        // opens on it and no editor sends or discards it.
        let queueing: UUID = workUnderWay.begin(accountID)
        defer { workUnderWay.end(queueing) }
        guard let token = compose.take(draftID) else {
            // A send or a discard owns it. If that fails the draft is
            // still there, so the offer stays.
            offerCancelUndo(draftID: draftID, accountID: accountID)
            return false
        }
        defer { compose.giveBack(draftID, token) }
        let editors: [ComposeModel] = compose.editors(ofDraft: draftID)
        guard editors.filter(\.hasUnsavedEdit).count <= 1 else {
            // Two editors with text of their own: saving one would write over the other.
            offerCancelUndo(
                draftID: draftID, accountID: accountID, label: "Undo failed: the draft is open twice with different edits")
            return false
        }
        var held: [ComposeModel] = []
        for editor in editors {
            let hold: ComposeModel.QueueingHold = await editor.holdForQueueing()
            guard hold == .held else {
                held.forEach { $0.endHold(queued: nil) }
                // A kept editor whose text was written now, or whose
                // emptied draft was deleted now, has nothing left to keep.
                editors.forEach { compose.forgetIfSettled($0.id) }
                let why: String?
                switch hold {
                case .notSaved(let failed):
                    why = failed
                case .stillAdding:
                    why = "Undo failed: \(ComposeModel.stillAdding)"
                case .notAdded:
                    why = "Undo failed: a file could not be added"
                case .held, .notEdited:
                    why = nil
                }
                if editor.savedDraftID == nil {
                    // An emptied reply: its draft is deleted, there is nothing to queue.
                    await refreshDrafts()
                } else if let why {
                    offerCancelUndo(draftID: draftID, accountID: accountID, label: why)
                }
                // Else it is being sent, or was sent or discarded just now: that decides what becomes of the draft.
                return false
            }
            held.append(editor)
        }
        // As a Send from one of them: newer than the answer to a Remove dialog.
        held.forEach { settings.namedDrafts.noteSent($0) }
        let service: MailService = self.service
        let undoSeconds: Int = general.undoSendSeconds
        do {
            let outboxID: Int64 = try await Background.run {
                try service.sendCancelledAgain(savedDraftId: draftID, undoSeconds: UInt32(undoSeconds))
            }
            // A read of the draft still under way must not open it.
            draftChanged(draftID)
            draftGone(draftID)
            for editor in held {
                editor.endHold(queued: outboxID)
                compose.remove(editor.id)
            }
            await outbox.refresh()
            let owner: Int64 = outbox.entries.first { $0.id == outboxID }?.accountId ?? accountID
            delivery.schedule(
                .send(outboxID: outboxID, accountID: owner),
                after: DeliveryCoordinator.sendDelay(undoSeconds: undoSeconds))
            await refreshLive()
            await refreshDrafts()
            return true
        } catch {
            held.forEach { $0.endHold(queued: nil) }
            notice = "Undo failed: \(ErrorText.describe(error))"
            return false
        }
    }
}

/// Reading a waiting message for the Outbox's reading pane.
extension AppModel {
    /// A waiting message as it will be sent, read off the main thread.
    ///
    /// - Parameter id: The outbox id.
    /// - Returns: The message, or `nil` when gone or unreadable.
    public func outgoingMessage(_ id: Int64) async -> OutgoingMessage? {
        if let sample = outbox.snapshot?.messages[id] {
            return sample
        }
        let service: MailService = self.service
        return (try? await Background.run { try service.outgoingMessage(outboxId: id) }) ?? nil
    }

    /// Serves a waiting message's inline images to its web view, off the main thread.
    ///
    /// - Parameter id: The outbox id.
    /// - Returns: The loader.
    func outgoingImageLoader(_ id: Int64) -> CIDSchemeHandler.Loader {
        let service: MailService = self.service
        return { _, contentID in
            try await Background.run { try service.outgoingInlineImage(outboxId: id, contentId: contentID) }
        }
    }
}
