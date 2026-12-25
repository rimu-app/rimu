import Foundation
import RimuCore

/// Deleting mail for good: "Empty Trash…", and the delete command on mail
/// that is in Trash already. Both ask first; what is deleted is the plan
/// the confirmation counted. The server hears of it once the undo window
/// has passed, and until then Undo brings everything back.
extension AppModel {
    /// How long a deletion can be taken back: as long as its toast shows.
    static let deletionUndoWindow: Duration = UndoModel.defaultWindow

    // MARK: What is in Trash

    /// Whether a row is listed in a Trash, where deleting is for good.
    ///
    /// - Parameter row: The row.
    /// - Returns: `true` for a row of a Trash mailbox.
    func isInTrash(_ row: MessageRow) -> Bool {
        row.mailboxId.flatMap { sidebar.mailbox(id: $0) }?.kind == .trash
    }

    /// Whether some mail is a Trash, which can be emptied.
    ///
    /// - Parameter scope: The mail.
    /// - Returns: `true` for the unified Trash and an account's own.
    func isTrash(_ scope: MailboxScope) -> Bool {
        switch scope {
        case .smart(let kind):
            return kind == .trash
        case .mailboxes(let ids):
            return !ids.isEmpty && ids.allSatisfy { sidebar.mailbox(id: $0)?.kind == .trash }
        }
    }

    /// The Trash the mailbox tab's list shows, if it shows one.
    var shownTrash: MailboxScope? {
        shownMailboxScope.flatMap { isTrash($0) ? $0 : nil }
    }

    /// How many messages some mail has, by the sidebar's counts.
    ///
    /// - Parameter scope: The mail.
    /// - Returns: The number.
    func messageTotal(of scope: MailboxScope) -> UInt32 {
        switch scope {
        case .smart(let kind):
            return sidebar.smart.first { $0.kind == kind }?.total ?? 0
        case .mailboxes(let ids):
            return ids.reduce(0) { $0 + (sidebar.mailbox(id: $1)?.total ?? 0) }
        }
    }

    /// The delete command's wording now: "Delete for Good…" for mail in
    /// Trash, else "Move to Trash".
    public var trashTitle: String {
        let rows: [MessageRow] = bulkTargets ?? actionRow.map { [$0] } ?? []
        return !rows.isEmpty && rows.allSatisfy(isInTrash) ? DeletionText.deleteForGood : MailCommand.trash.title
    }

    // MARK: The line over the Trash list

    /// What the line over the Trash list depends on.
    var trashContentsKey: TrashContentsKey {
        let scope: MailboxScope? = shownTrash
        return TrashContentsKey(scope: scope, total: scope.map(messageTotal) ?? 0, revision: labelRevision)
    }

    /// Count what the shown Trash holds, off the main thread. Nothing
    /// changes when another list shows by the time it is counted, or when
    /// counting fails (the line then has the link alone).
    func loadTrashContents() async {
        guard let scope = shownTrash else {
            deletion.contents = nil
            return
        }
        let service: MailService = self.service
        guard let plan = try? await Background.run({ try Self.planEmptying(scope, service: service) }), shownTrash == scope else {
            return
        }
        deletion.contents = TrashContents(scope: scope, messages: plan.messages, bytes: plan.bytes)
    }

    // MARK: Asking

    /// "Empty Trash…": count what is in a Trash now and ask. Nothing
    /// happens for mail that is no Trash or for an empty one.
    ///
    /// - Parameters:
    ///   - scope: The Trash.
    ///   - window: The main window as it was open when this was chosen; `nil` for now.
    func askToEmptyTrash(_ scope: MailboxScope, in window: MailWindow? = nil) async {
        guard isTrash(scope) else {
            return
        }
        await ask(.trash, rows: [], in: CommandPlace(tab: nil, source: list.source, window: window ?? mainWindow)) { service in
            try Self.planEmptying(scope, service: service)
        }
    }

    /// Carry out `askToEmptyTrash` from the menu, the palette or the link
    /// over the list: from the click on, the keys are the question's.
    ///
    /// - Parameter scope: The Trash.
    /// - Returns: The task.
    @discardableResult
    func startEmptyingTrash(_ scope: MailboxScope) -> Task<Void, Never> {
        startAsking { window in await self.askToEmptyTrash(scope, in: window) }
    }

    /// The delete command on one row: ask when it is in Trash.
    ///
    /// - Parameter target: What the command acts on.
    /// - Returns: `false` when the row is not in Trash: the command then moves it there.
    func askToDelete(_ target: CommandTarget) async -> Bool {
        guard let row = target.row, isInTrash(row) else {
            return false
        }
        await askToDelete([row], in: target.place)
        return true
    }

    /// The delete command on several rows: those outside Trash are moved
    /// there; when all are in Trash already, ask to delete them for good.
    ///
    /// - Parameters:
    ///   - rows: The rows.
    ///   - place: Where the command was given.
    func trashOrDelete(_ rows: [MessageRow], in place: CommandPlace) async {
        let outside: [MessageRow] = rows.filter { !isInTrash($0) }
        if outside.isEmpty {
            await askToDelete(rows, in: place)
        } else {
            await runBulk(.trash, on: outside, in: place)
        }
    }

    /// Ask to delete rows of a Trash for good, each as what it stands for
    /// where the command was given: its conversation, or the one message.
    ///
    /// - Parameters:
    ///   - rows: The rows.
    ///   - place: Where the command was given.
    private func askToDelete(_ rows: [MessageRow], in place: CommandPlace) async {
        guard !rows.isEmpty else {
            return
        }
        switch place.scope {
        case .conversation:
            var seen: Set<ListedConversation> = []
            let listed: [ListedConversation] = rows.compactMap { row in
                row.mailboxId.map { ListedConversation(mailboxId: $0, threadId: row.threadId) }
            }.filter { seen.insert($0).inserted }
            let threads: Int = Set(rows.map(\.threadId)).count
            await ask(.conversations(threads), rows: rows, in: place) { service in
                try service.planDeleteConversations(conversations: listed)
            }
        case .message:
            let listed: [ListedMessage] = rows.compactMap { row in
                row.mailboxId.map { ListedMessage(mailboxId: $0, messageId: row.id) }
            }
            await ask(.messages(rows.count), rows: rows, in: place) { service in try service.planDeleteMessages(messages: listed) }
        }
    }

    /// Work out what a deletion takes, off the main thread, and open the
    /// confirmation. The window's shortcuts act on nothing meanwhile. When nothing can be deleted there is no question: a
    /// notice says why, if anything was left out; nor when the window was
    /// closed since the command was given, before, while or after it was counted for.
    ///
    /// - Parameters:
    ///   - subject: What is deleted.
    ///   - rows: The list rows that go.
    ///   - place: Where the command was given.
    ///   - plan: Works out the copies.
    private func ask(
        _ subject: DeletionSubject, rows: [MessageRow], in place: CommandPlace,
        plan: @escaping @Sendable (MailService) throws -> DeletionPlanInfo
    ) async {
        guard isOpen(place.window) else {
            return
        }
        let service: MailService = self.service
        let planned: DeletionPlanInfo
        let question: UUID = questions.begin(in: place.window)
        do {
            planned = try await Background.run { try plan(service) }
            guard questions.end(question) else {
                // Its window is closed.
                return
            }
        } catch {
            guard questions.end(question) else {
                return
            }
            notice = DeletionText.failed(subject, reason: ErrorText.describe(error))
            return
        }
        guard planned.messages > 0 else {
            if planned.skipped > 0 {
                notice = DeletionText.failed(subject, reason: DeletionText.notConfirmed)
            } else {
                await refreshAfterChange()
            }
            return
        }
        rowMenu = nil
        deletion.ask(DeletionRequest(subject: subject, plan: planned, rows: rows, place: place))
    }

    /// What emptying a Trash deletes.
    ///
    /// - Parameters:
    ///   - scope: The Trash.
    ///   - service: The core.
    /// - Returns: The plan.
    /// - Throws: `RimuError` when the store fails.
    nonisolated private static func planEmptying(_ scope: MailboxScope, service: MailService) throws -> DeletionPlanInfo {
        switch scope {
        case .smart(let kind):
            return try service.planEmptySmartMailbox(kind: kind)
        case .mailboxes(let ids):
            return try service.planEmptyMailboxes(mailboxIds: ids)
        }
    }

    // MARK: The confirmation

    /// The confirmation to show in a window: the question goes to the
    /// window the command was given in.
    ///
    /// - Parameter window: The window.
    /// - Returns: The request, or `nil` when that window has none.
    func deletionRequest(in window: MailWindow) -> DeletionRequest? {
        deletion.requests[window]
    }

    /// The confirmation's "Cancel", Esc, or a click on the dimmed window:
    /// nothing is deleted. A question in another window stays.
    ///
    /// - Parameter window: The window it is in.
    func cancelDeletion(in window: MailWindow) {
        deletionRequest(in: window).map { _ = deletion.end($0) }
    }

    /// A key while the confirmation is open: Esc cancels; Return is taken
    /// and does nothing, so it never deletes; the arrows go on.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - window: The window it is in.
    /// - Returns: Whether the key was taken.
    func handleDeletionKey(_ key: PaletteKey, in window: MailWindow) -> Bool {
        switch key {
        case .close:
            cancelDeletion(in: window)
            return true
        case .run:
            return true
        case .up, .down:
            return false
        }
    }

    /// The confirmation's red button: delete exactly what it counted. The
    /// rows go, the cursor moves on as after Move to Trash, the toast offers
    /// Undo while the server has not heard of it, and counts, list and open
    /// conversations are read again.
    ///
    /// - Parameter request: The question that was answered; ignored when its window does not show it any more.
    /// - Returns: The task.
    @discardableResult
    func startConfirmedDeletion(_ request: DeletionRequest) -> Task<Void, Never> {
        guard deletion.end(request) else {
            return Task {}
        }
        let ids: Set<UInt64> = Set(request.rows.map(\.id))
        let isUnderCursor: Bool = isInList(request.place) && movesCursor(removing: ids)
        return startChanging(isUnderCursor ? .rows(ids) : .flags) { await self.deleteForGood(request) }
    }

    /// Carry out `startConfirmedDeletion`.
    ///
    /// - Parameter request: The question that was answered.
    func confirmDeletion(_ request: DeletionRequest) async {
        await startConfirmedDeletion(request).value
    }

    /// Carry out a deletion that was confirmed.
    ///
    /// - Parameter request: The question that was answered.
    private func deleteForGood(_ request: DeletionRequest) async {
        let service: MailService = self.service
        let accountIDs: Set<Int64> = Set(request.plan.parts.compactMap { sidebar.account(owning: $0.mailboxId)?.id })
        let undoSeconds: UInt32 = UInt32(Self.deletionUndoWindow.components.seconds)
        let started: ContinuousClock.Instant = ContinuousClock.now
        let batch: BatchInfo
        do {
            batch = try await Background.run { try service.deleteForGood(plan: request.plan, undoSeconds: undoSeconds) }
        } catch {
            notice = DeletionText.failed(request.subject, reason: ErrorText.describe(error))
            return
        }
        guard let id = batch.id else {
            // Everything left the Trash while the question was open.
            await refreshAfterChange()
            return
        }
        let label: String = DeletionText.done(request.subject, messages: batch.messages)
        undo.present(
            UndoOffer(
                kind: .deletedForGood(batchID: id, messageID: request.rows.first?.id, accountIDs: accountIDs), label: label,
                accountID: accountIDs.count == 1 ? accountIDs.first : nil),
            lifetime: Self.deletionUndoWindow)
        await removeDeleted(request)
        await batchQueued(label, accountIDs: accountIDs, duration: ContinuousClock.now - started)
    }

    /// Take the deleted rows out of the list and open the next one, or close
    /// the mail tab or window that showed the conversation. Rows that were
    /// neither selected nor open (the right-click menu's) leave the open
    /// conversation and the selection as they are.
    ///
    /// - Parameter request: The carried out deletion.
    private func removeDeleted(_ request: DeletionRequest) async {
        guard !request.rows.isEmpty else {
            return
        }
        guard isInList(request.place) else {
            if let tab = request.place.tabToClose {
                closeDetached(tab)
            }
            return
        }
        let removed: Set<UInt64> = Set(request.rows.map(\.id))
        let next: UInt64? = ListSelection.cursorAfterRemoving(removed, from: list.rows.map(\.id), unread: list.unreadIDs)
        let staysPut: Bool = !movesCursor(removing: removed)
        if !staysPut {
            list.multi.clear()
        }
        for id in removed {
            list.remove(id)
        }
        if !staysPut {
            let opening: CursorMove = beginShow(next, markRead: true, isChoice: false)
            runningTurn?.arrive()
            await finish(opening)
        }
    }
}
