import Foundation
import RimuCore

/// Multiple selection in the mailbox tab's list: selecting, the bulk
/// actions over the selection, and the Move picker.
extension AppModel {
    // MARK: Selecting

    /// Whether the shown list takes multiple selection: the mailbox tab, and
    /// not the Outbox or a Drafts list (no design there).
    public var selectionAllowed: Bool {
        guard tabs.active == nil else {
            return false
        }
        switch list.source {
        case .outbox, .none:
            return false
        case .smart(let kind):
            return kind != .drafts
        case .mailbox(let id):
            return sidebar.mailbox(id: id)?.kind != .drafts
        case .mailboxes, .search:
            return true
        }
    }

    /// The conversation rows of the list, in order.
    private var rowIDs: [UInt64] {
        list.rows.map(\.id)
    }

    /// ⌘-click: toggle a conversation in or out of the selection (a child
    /// row toggles its conversation).
    ///
    /// - Parameter rowID: The conversation's list row.
    public func toggleSelection(_ rowID: UInt64) async {
        guard selectionAllowed else {
            return
        }
        list.multi.toggle(rowID, cursor: list.selectedID)
        await selectionChanged()
    }

    /// ⇧-click: select the conversations from the cursor to a row.
    ///
    /// - Parameter rowID: The clicked conversation.
    public func selectRange(to rowID: UInt64) async {
        guard selectionAllowed else {
            return
        }
        list.multi.selectRange(from: list.selectedID, to: rowID, rows: rowIDs)
        await selectionChanged()
    }

    /// ⇧j / ⇧k / ⇧↓ / ⇧↑: move the cursor and extend (or shrink) the selection.
    ///
    /// - Parameter delta: +1 down, -1 up.
    public func extendSelection(by delta: Int) async {
        guard selectionAllowed else {
            return
        }
        let cursor: UInt64? = list.multi.extend(cursor: list.selectedID, by: delta, rows: rowIDs)
        list.select(cursor)
        await selectionChanged()
    }

    /// ⌘A: select every conversation of the list, loading the rest of it first.
    public func selectAllConversations() async {
        guard selectionAllowed else {
            return
        }
        await list.loadAll()
        list.multi.selectAll(rowIDs)
        await selectionChanged()
    }

    /// Esc, a plain click, `j` / `k`: clear the selection (the cursor stays).
    public func clearSelection() {
        list.multi.clear()
    }

    /// After the selection changed: with two or more the reading pane shows
    /// the bulk view; with fewer it shows the cursor row's conversation.
    private func selectionChanged() async {
        if list.multi.count >= 2 {
            return
        }
        if let cursor = list.selectedID, reader.state.row?.id != cursor {
            await show(cursor, markRead: true)
        }
    }

    /// Whether the reading pane shows the bulk view (two or more selected).
    public var showsBulkView: Bool {
        tabs.active == nil && list.multi.count >= 2
    }

    /// The rows a bulk action acts on: the selection, when it is more than
    /// the cursor row alone; else `nil` (the single-row action applies).
    var bulkTargets: [MessageRow]? {
        let selected: [MessageRow] = list.selectedRows
        guard !selected.isEmpty, tabs.active == nil else {
            return nil
        }
        if selected.count == 1 && selected[0].id == list.selectedID {
            return nil
        }
        return selected
    }

    /// The accounts a set of rows belongs to (by their mailboxes).
    ///
    /// - Parameter rows: The rows.
    /// - Returns: The account ids.
    func accounts(of rows: [MessageRow]) -> Set<Int64> {
        Set(rows.compactMap { $0.mailboxId.flatMap { sidebar.account(owning: $0)?.id } })
    }

    /// The Bulk actions buttons' state for the selection.
    public var bulkState: BulkActionsState {
        let rows: [MessageRow] = list.selectedRows
        return BulkActionsState(rows: rows, accountCount: accounts(of: rows).count)
    }

    // MARK: Bulk actions

    /// Run an action over several conversations, each through its own
    /// mailbox, collecting every action id into one undo; what succeeded
    /// stays done and undoable when another fails (the failure shows the
    /// usual "<Command> failed: …" notice). Archive, Delete and Move clear
    /// the selection and put the cursor on the row above the removed ones
    /// while unread mail remains above, else on the row after the last one.
    ///
    /// - Parameters:
    ///   - action: The action.
    ///   - rows: The conversations.
    ///   - destination: The mailbox to move to (Move only).
    func runBulk(_ action: BulkAction, on rows: [MessageRow], destination: Int64? = nil) async {
        let service: MailService = self.service
        let started: ContinuousClock.Instant = ContinuousClock.now
        var ids: [Int64] = []
        var done: [MessageRow] = []
        var failure: String?
        for row in rows {
            guard let mailbox = row.mailboxId else {
                failure = failure ?? Self.noMailboxForActions
                continue
            }
            let threadID: Int64 = row.threadId
            let messageID: UInt64 = row.id
            do {
                let got: [Int64] = try await Background.run { () throws -> [Int64] in
                    switch action {
                    case .archive:
                        return try service.archiveThread(mailboxId: mailbox, threadId: threadID)
                    case .trash:
                        return try service.trashThread(mailboxId: mailbox, threadId: threadID)
                    case .move:
                        guard let destination else {
                            return []
                        }
                        return try service.moveThreadTo(mailboxId: mailbox, threadId: threadID, destinationId: destination)
                    case .markRead, .markUnread:
                        return try service.setThreadRead(mailboxId: mailbox, threadId: threadID, read: action == .markRead)
                    case .star, .unstar:
                        return try service.setStarred(mailboxId: mailbox, messageId: messageID, starred: action == .star)
                            .map { [$0] } ?? []
                    }
                }
                ids += got
                done.append(row)
            } catch {
                failure = failure ?? ErrorText.describe(error)
            }
        }
        if let failure {
            notice = "\(action.commandTitle) failed: \(failure)"
        }
        guard !done.isEmpty else {
            return
        }
        let accountIDs: Set<Int64> = accounts(of: done)
        let label: String = action.label(count: done.count)
        logBulk(action, rows: done, accounts: accountIDs, duration: ContinuousClock.now - started)
        if action.removesRows {
            let before: [UInt64] = list.rows.map(\.id)
            let next: UInt64? = ListSelection.cursorAfterRemoving(Set(done.map(\.id)), from: before, unread: list.unreadIDs)
            list.multi.clear()
            for row in done {
                list.remove(row.id)
            }
            if !ids.isEmpty {
                undo.present(
                    UndoOffer(
                        kind: .move(.group(ids), messageID: done[0].id), label: label,
                        accountID: accountIDs.count == 1 ? accountIDs.first : nil))
            }
            await show(next, markRead: true)
        } else {
            for row in done {
                list.update(row.id) { changed in
                    switch action {
                    case .markRead:
                        changed.isRead = true
                    case .markUnread:
                        changed.isRead = false
                    case .star:
                        changed.isStarred = true
                    case .unstar:
                        changed.isStarred = false
                    case .archive, .trash, .move:
                        break
                    }
                }
            }
            if let updated = list.selectedRow {
                reader.refresh(updated)
            }
            if !ids.isEmpty {
                undo.present(
                    UndoOffer(
                        kind: .flag(.group(ids), messageID: done[0].id), label: label,
                        accountID: accountIDs.count == 1 ? accountIDs.first : nil))
            }
        }
        for accountID in accountIDs {
            delivery.schedule(.actions(accountID: accountID), after: DeliveryCoordinator.actionDelay)
        }
        await sidebar.load()
    }

    /// One Activity row for a bulk action ("Archived 12 conversations"), with
    /// the account when it is one; a single conversation uses the usual wording.
    ///
    /// - Parameters:
    ///   - action: The action.
    ///   - rows: The conversations it acted on.
    ///   - accounts: Their accounts.
    ///   - duration: How long it took.
    private func logBulk(_ action: BulkAction, rows: [MessageRow], accounts: Set<Int64>, duration: Duration) {
        let accountID: Int64? = accounts.count == 1 ? accounts.first : nil
        let name: String? = accountID.flatMap { accountName($0) }
        switch action {
        case .archive, .trash:
            if rows.count == 1 {
                activity.record(
                    ActivityEvents.moved(
                        action == .archive ? .archive : .trash, conversation: true, accountID: accountID, accountName: name,
                        duration: duration, now: Date()))
                return
            }
        case .move, .markRead, .markUnread, .star, .unstar:
            break
        }
        activity.record(
            ActivityEntry(
                time: Date(), accountID: accountID, accountName: name, status: .done, text: action.label(count: rows.count),
                result: ActivityFormat.actionDuration(duration), detail: nil))
    }

    /// The bulk counterpart of a command over the selection, if it has one.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - rows: The selected conversations.
    /// - Returns: `true` when the command was carried out over the selection.
    func performBulk(_ command: MailCommand, on rows: [MessageRow]) async -> Bool {
        switch command {
        case .archive:
            await runBulk(.archive, on: rows)
        case .trash:
            await runBulk(.trash, on: rows)
        case .markRead:
            await runBulk(.markRead, on: rows)
        case .markUnread:
            await runBulk(.markUnread, on: rows)
        case .toggleStar:
            await runBulk(rows.allSatisfy(\.isStarred) ? .unstar : .star, on: rows)
        case .move:
            openMovePicker(for: rows)
        case .next, .previous, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward,
            .nextInThread, .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount,
            .openInNewTab, .closeTab, .openConversation,
            .goToInbox, .showActivity, .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll:
            return false
        }
        return true
    }

    // MARK: Move picker

    /// Open the Move picker for conversations of one account (`v`, the Move
    /// button); across accounts Move does nothing.
    ///
    /// - Parameter rows: The conversations.
    public func openMovePicker(for rows: [MessageRow]) {
        let accountIDs: Set<Int64> = accounts(of: rows)
        guard !rows.isEmpty, accountIDs.count == 1, let accountID = accountIDs.first,
            let index = sidebar.sections.firstIndex(where: { $0.id == accountID })
        else {
            return
        }
        let section: AccountSection = sidebar.sections[index]
        let current: Set<Int64> = Set(rows.compactMap(\.mailboxId))
        movePicker = MovePickerModel(
            rows: rows, accountName: section.name, accountIndex: index,
            destinations: MovePicker.destinations(in: section, excluding: current))
    }

    /// Close the Move picker without moving (Esc, a click outside).
    public func closeMovePicker() {
        movePicker = nil
    }

    /// Move the picker's conversations to a destination (Enter, a click).
    ///
    /// - Parameter destination: The mailbox.
    public func move(to destination: MoveDestination) async {
        guard let picker = movePicker else {
            return
        }
        movePicker = nil
        await runBulk(.move(folder: destination.title), on: picker.rows, destination: destination.mailboxID)
    }
}
