import Foundation
import RimuCore

/// Multiple selection in the mailbox tab's list: selecting, the bulk
/// actions over the selection, and the Move picker.
extension AppModel {
    // MARK: Selecting

    /// Whether the shown list takes multiple selection: the mailbox tab, and
    /// not the Outbox or a Drafts list (no design there).
    public var selectionAllowed: Bool {
        guard frontTab == nil else {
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
        await finish(beginToggling(rowID))
    }

    /// The part of `toggleSelection` that waits for nothing.
    ///
    /// - Parameter rowID: The conversation's list row.
    /// - Returns: What is left to do.
    func beginToggling(_ rowID: UInt64) -> CursorMove {
        guard selectionAllowed else {
            return .nothing
        }
        noteChoice(.list)
        list.multi.toggle(rowID, cursor: list.selectedID)
        return selectionChanged()
    }

    /// ⇧-click: select the conversations from the cursor to a row.
    ///
    /// - Parameter rowID: The clicked conversation.
    public func selectRange(to rowID: UInt64) async {
        await finish(beginSelectingRange(to: rowID))
    }

    /// The part of `selectRange` that waits for nothing.
    ///
    /// - Parameter rowID: The clicked conversation.
    /// - Returns: What is left to do.
    func beginSelectingRange(to rowID: UInt64) -> CursorMove {
        guard selectionAllowed else {
            return .nothing
        }
        noteChoice(.list)
        list.multi.selectRange(from: list.selectedID, to: rowID, rows: rowIDs)
        return selectionChanged()
    }

    /// ⇧j / ⇧k / ⇧↓ / ⇧↑: move the cursor and extend (or shrink) the selection.
    ///
    /// - Parameter delta: +1 down, -1 up.
    /// - Returns: What is left to do.
    func beginExtending(by delta: Int) -> CursorMove {
        guard selectionAllowed else {
            return .nothing
        }
        noteChoice(.list)
        let cursor: UInt64? = list.multi.extend(cursor: list.selectedID, by: delta, rows: rowIDs)
        list.select(cursor)
        return selectionChanged()
    }

    /// ⌘A: select every row of the list, loading the rest of it first. Nothing
    /// new is selected when that fails, or when another list is chosen or a
    /// row clicked meanwhile. When a search could not be read after a change,
    /// it is read again before, so that mail moved away is not selected.
    public func selectAllConversations() async {
        guard selectionAllowed else {
            return
        }
        let turn: CommandTurn? = CommandTurn.Scope.current
        let shown: Int = list.generation
        if list.isOutdated {
            await refreshAfterChange()
        }
        // Again when a command given before moves something meanwhile.
        repeat {
            if shown == list.generation, list.mayListMovedMail {
                await settleInSearch([], arrives: false)
            }
            guard shown == list.generation, !list.mayListMovedMail else {
                return
            }
            let isSelected: Bool = await list.selectAll(while: { turn?.goesOn ?? true })
            showListedRow()
            if isSelected {
                let move: CursorMove = selectionChanged()
                turn?.arrive()
                await finish(move)
                return
            }
        } while list.mayListMovedMail && turn?.goesOn ?? true
    }

    /// A plain click, `j` / `k`: clear the selection; the cursor stays, and
    /// the row chosen next opens.
    public func clearSelection() {
        list.multi.clear()
    }

    /// Esc: clear the selection, with the cursor on the conversation the
    /// reading pane shows again. ⇧j / ⇧k moved it away without opening
    /// anything, and the next command has to act on what is seen. When that
    /// row left the list the cursor's row opens.
    func leaveSelection() async {
        await finish(endSelection())
    }

    /// The part of `leaveSelection` that waits for nothing: the selection is
    /// cleared and the cursor is where the next command finds it.
    ///
    /// - Returns: What is left to do: load the cursor's row when what the
    ///   reading pane showed left the list.
    func endSelection() -> CursorMove {
        noteChoice(.list)
        clearSelection()
        let shown: MessageRow? = reader.state.row
        guard list.selectedID != shown?.id else {
            return .nothing
        }
        guard let shown, let row = listRow(showing: shown) else {
            return beginShow(list.selectedID, markRead: true)
        }
        list.select(row.id)
        return .nothing
    }

    /// Whether Esc given now clears the selection: there is one, and nothing
    /// `perform` lets Esc act on first (a message file's or another message window, the find bar).
    var escapeEndsSelection: Bool {
        !list.multi.isEmpty && findToLeave == nil && messageFileUnavailableReason(.clearSearch) == nil
            && (messageWindows.focused == nil || Self.runsInMessageWindow(.clearSearch))
    }

    /// The list row of what the reading pane shows.
    ///
    /// - Parameter shown: The reader's row.
    /// - Returns: The same row, or its conversation's when that stands for
    ///   another message by now; `nil` when neither is listed.
    func listRow(showing shown: MessageRow) -> MessageRow? {
        list.rows.first { $0.id == shown.id }
            ?? (list.showsConversations ? list.rows.first { $0.threadId == shown.threadId } : nil)
    }

    /// After the selection changed: with two or more the reading pane shows
    /// the bulk view; with fewer it shows the cursor row's conversation.
    ///
    /// - Returns: What is left to do.
    private func selectionChanged() -> CursorMove {
        guard list.multi.count < 2, let cursor = list.selectedID, reader.state.row?.id != cursor else {
            return .nothing
        }
        return beginShow(cursor, markRead: true)
    }

    /// Whether the reading pane shows the bulk view (two or more selected).
    public var showsBulkView: Bool {
        tabs.active == nil && list.multi.count >= 2
    }

    /// The rows a bulk action acts on: the selection, when it is more than
    /// the cursor row alone; else `nil` (the single-row action applies).
    var bulkTargets: [MessageRow]? {
        detached == nil ? listSelection : nil
    }

    /// The selection of the mailbox tab's list, whichever tab is in front,
    /// when it is more than the cursor row alone; else `nil`.
    var listSelection: [MessageRow]? {
        let selected: [MessageRow] = list.selectedRows
        guard !selected.isEmpty else {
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

    /// Run an action over several rows, each through its own mailbox and as
    /// what it stands for where the command was given (`CommandPlace.scope`:
    /// a conversation, or the one message of a search result), collecting
    /// every action id into one undo; what succeeded stays done and undoable when another fails (the failure shows the
    /// usual "<Command> failed: …" notice; a row without a mailbox, or whose
    /// folder is no longer listed, fails with `noMailboxForActions`). Archive, Delete and Move clear
    /// the selection and put the cursor on the row above the removed ones
    /// while unread mail remains above, else on the row after the last one.
    /// From search results only the rows leave that are not found any more (`goOnInSearch`).
    ///
    /// - Parameters:
    ///   - action: The action.
    ///   - rows: The rows.
    ///   - destination: The mailbox to move to (Move only).
    ///   - given: Where the command was given; `nil` for here and now.
    func runBulk(
        _ action: BulkAction, on rows: [MessageRow], destination: Int64? = nil, in given: CommandPlace? = nil
    ) async {
        let ids: Set<UInt64> = Set(rows.map(\.id))
        guard action.removesRows, movesCursor(removing: ids) else {
            await carryOutBulk(action, on: rows, destination: destination, in: given)
            return
        }
        await changing(.rows(ids)) { await carryOutBulk(action, on: rows, destination: destination, in: given) }
    }

    /// Whether the cursor or the selection goes when rows leave the list.
    /// Not for rows acted on from the right-click menu that are neither.
    ///
    /// - Parameter ids: The rows.
    /// - Returns: `false` when the open conversation and the selection stay as they are.
    func movesCursor(removing ids: Set<UInt64>) -> Bool {
        ids == list.multi.ids || (list.selectedID.map(ids.contains) ?? false)
    }

    /// Carry out `runBulk`.
    ///
    /// - Parameters:
    ///   - action: The action.
    ///   - rows: The rows.
    ///   - destination: The mailbox to move to (Move only).
    ///   - given: Where the command was given; `nil` for here and now.
    private func carryOutBulk(
        _ action: BulkAction, on rows: [MessageRow], destination: Int64?, in given: CommandPlace?
    ) async {
        let service: MailService = self.service
        let started: ContinuousClock.Instant = ContinuousClock.now
        let place: CommandPlace = given ?? commandPlace(for: rows)
        let scope: RowScope = action.scope(for: place.scope)
        var ids: [Int64] = []
        var done: [MessageRow] = []
        var failure: String?
        // A mark comes after the one a message got by being expanded.
        _ = await markingExpanded?.result
        for row in rows {
            guard let mailbox = row.mailboxId, actionMailboxIsListed(row) else {
                failure = failure ?? Self.noMailboxForActions
                continue
            }
            do {
                let got: [Int64] = try await Background.run {
                    try action.queue(on: row, in: mailbox, scope: scope, destination: destination, service: service)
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
        let label: String = action.label(count: done.count, of: scope)
        logBulk(action, rows: done, scope: scope, accounts: accountIDs, duration: ContinuousClock.now - started)
        if action.removesRows, !isInList(place) {
            // A mail tab's conversation left its mailbox: close the tab and
            // refresh the mailbox tab, whose list may show it. So may the
            // list of another mailbox chosen meanwhile.
            if !ids.isEmpty {
                undo.present(
                    UndoOffer(
                        kind: .move(.group(ids), messageID: done[0].id), label: label,
                        accountID: accountIDs.count == 1 ? accountIDs.first : nil))
            }
            for accountID in accountIDs {
                delivery.schedule(.actions(accountID: accountID), after: DeliveryCoordinator.actionDelay)
            }
            await leaveTab(of: place)
            return
        }
        if action.removesRows {
            let removed: Set<UInt64> = Set(done.map(\.id))
            let next: UInt64? = list.nextAfterRemoving(removed)
            // Rows acted on from the right-click menu that are neither the
            // selection nor the cursor row: the open conversation and the
            // selection stay as they are.
            let staysPut: Bool = Set(rows.map(\.id)) != list.multi.ids && !(list.selectedID.map(removed.contains) ?? false)
            if !staysPut {
                list.multi.clear()
            }
            if !ids.isEmpty {
                undo.present(
                    UndoOffer(
                        kind: .move(.group(ids), messageID: done[0].id), label: label,
                        accountID: accountIDs.count == 1 ? accountIDs.first : nil))
            }
            if list.isSearch {
                await goOnInSearch(after: done, of: scope, by: ids, movesCursor: !staysPut, arrives: failure == nil)
            } else {
                for row in done {
                    list.remove(row.id)
                }
                let opening: CursorMove = staysPut ? .nothing : beginShow(next, markRead: true, isChoice: false)
                if failure == nil {
                    runningTurn?.arrive()
                }
                await finish(opening)
            }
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
                    case .archive, .trash, .spam, .notSpam, .move, .addLabel, .removeLabel:
                        break
                    }
                }
            }
            switch action {
            case .markRead:
                showRead(done, read: true, scope: scope)
            case .markUnread:
                showRead(done, read: false, scope: scope)
            case .star, .unstar, .archive, .trash, .spam, .notSpam, .move, .addLabel, .removeLabel:
                break
            }
            labelRevision += 1
            if let updated = list.selectedRow {
                reader.refresh(updated)
            }
            if !ids.isEmpty {
                undo.present(
                    UndoOffer(
                        kind: .flag(.group(ids), messageID: done[0].id), label: label,
                        accountID: accountIDs.count == 1 ? accountIDs.first : nil))
            }
            switch action {
            // The rows show their labels, and the search can be for that one.
            case .addLabel where list.isSearch:
                await settleInSearch(list.rowsChanged(with: done, of: scope), arrives: failure == nil)
            case .removeLabel where list.isSearch:
                await settleInSearch(list.rowsChanged(with: done, of: scope, label: destination), arrives: failure == nil)
            case .archive, .trash, .spam, .notSpam, .move, .addLabel, .removeLabel, .markRead, .markUnread, .star, .unstar:
                if failure == nil {
                    runningTurn?.arrive()
                }
            }
        }
        for accountID in accountIDs {
            delivery.schedule(.actions(accountID: accountID), after: DeliveryCoordinator.actionDelay)
        }
        await sidebar.load()
    }

    /// Show in the open conversations (the reading pane, the mail tabs and
    /// the message windows) that rows were marked read or unread.
    ///
    /// - Parameters:
    ///   - rows: The rows.
    ///   - read: The new state.
    ///   - scope: What each stood for: only that message changes, wherever
    ///     its conversation is open, or every message of its conversation.
    func showRead(_ rows: [MessageRow], read: Bool, scope: RowScope) {
        let threads: Set<Int64> = Set(rows.map(\.threadId))
        for shown in [reader] + conversationTabs.map(\.reader) {
            switch scope {
            case .message:
                shown.setRead(rows.map(\.id), read: read)
            case .conversation:
                if let row = shown.state.row, threads.contains(row.threadId) {
                    shown.setRead(shown.state.messages.map(\.id), read: read)
                }
            }
        }
    }

    /// One Activity row for a bulk action ("Archived 12 conversations"), with
    /// the account when it is one; a single row uses the usual wording.
    ///
    /// - Parameters:
    ///   - action: The action.
    ///   - rows: The rows it acted on.
    ///   - scope: What each stood for.
    ///   - accounts: Their accounts.
    ///   - duration: How long it took.
    private func logBulk(
        _ action: BulkAction, rows: [MessageRow], scope: RowScope, accounts: Set<Int64>, duration: Duration
    ) {
        let accountID: Int64? = accounts.count == 1 ? accounts.first : nil
        let name: String? = accountID.flatMap { accountName($0) }
        switch action {
        case .archive, .trash:
            if rows.count == 1 {
                activity.record(
                    ActivityEvents.moved(
                        action == .archive ? .archive : .trash, conversation: scope == .conversation, accountID: accountID,
                        accountName: name, duration: duration, now: Date()))
                return
            }
        case .spam, .notSpam:
            if rows.count == 1 {
                activity.record(
                    ActivityEvents.moved(
                        action == .spam ? .spam : .notSpam, conversation: scope == .conversation, accountID: accountID,
                        accountName: name, duration: duration, now: Date()))
                return
            }
        case .move, .markRead, .markUnread, .star, .unstar, .addLabel, .removeLabel:
            break
        }
        activity.record(
            ActivityEntry(
                time: Date(), accountID: accountID, accountName: name, status: .done,
                text: action.label(count: rows.count, of: scope), result: ActivityFormat.actionDuration(duration), detail: nil))
    }

    /// The bulk counterpart of a command over the selection, if it has one.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - rows: The selected conversations.
    ///   - place: Where the command was given.
    /// - Returns: `true` when the command was carried out over the selection.
    func performBulk(_ command: MailCommand, on rows: [MessageRow], in place: CommandPlace) async -> Bool {
        switch command {
        case .archive:
            await runBulk(.archive, on: rows, in: place)
        case .trash:
            await trashOrDelete(rows, in: place)
        case .spam:
            await performBulkSpam(on: rows, in: place)
        case .snooze:
            await performSnooze(on: rows, place: .window, in: place)
        case .markRead:
            await runBulk(.markRead, on: rows, in: place)
        case .markUnread:
            await runBulk(.markUnread, on: rows, in: place)
        case .toggleRead:
            await runBulk(rows.allSatisfy(\.isRead) ? .markUnread : .markRead, on: rows, in: place)
        case .toggleStar:
            await runBulk(rows.allSatisfy(\.isStarred) ? .unstar : .star, on: rows, in: place)
        case .move:
            openMovePicker(for: rows, in: place)
        case .label:
            await openLabelPicker(for: rows, in: place)
        case .next, .previous, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward,
            .nextInThread, .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount,
            .openInNewTab, .openInNewWindow, .closeTab, .openConversation,
            .goToInbox, .showActivity, .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll,
            .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments:
            return false
        case .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments,
            .findInMessage, .findNextMatch, .findPreviousMatch:
            // Several selected conversations are not printed, saved, shown as source or searched: the command does nothing.
            break
        }
        return true
    }

    // MARK: Move picker

    /// Open the Move picker for conversations of one account (`v`, the Move
    /// button); across accounts Move does nothing.
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - given: Where the command was given; `nil` for here and now.
    func openMovePicker(for rows: [MessageRow], in given: CommandPlace? = nil) {
        let accountIDs: Set<Int64> = accounts(of: rows)
        let place: CommandPlace = given ?? commandPlace(for: rows)
        guard isOpen(place.window), question(in: mainWindow) == nil, !rows.isEmpty, accountIDs.count == 1, let accountID = accountIDs.first,
            let index = sidebar.sections.firstIndex(where: { $0.id == accountID })
        else {
            return
        }
        let section: AccountSection = sidebar.sections[index]
        let current: Set<Int64> = Set(rows.compactMap(\.mailboxId))
        movePicker = MovePickerModel(
            rows: rows, accountID: accountID, accountName: section.name, accountIndex: index,
            destinations: MovePicker.destinations(in: section, order: sidebar.order(of: accountID), excluding: current), place: place)
    }

    /// Close the Move picker without moving (Esc, a click outside).
    public func closeMovePicker() {
        movePicker = nil
    }

    /// Move the picker's conversations to a destination (Enter, a click).
    ///
    /// - Parameters:
    ///   - picker: The picker, closed by now.
    ///   - destination: The mailbox.
    private func move(_ picker: MovePickerModel, to destination: MoveDestination) async {
        let place: CommandPlace = picker.place.now
        await runBulk(.move(folder: destination.title), on: picker.rows, destination: destination.mailboxID, in: place)
    }

    // MARK: Label picker

    /// Whether a row belongs to an account whose folders are labels (Gmail).
    ///
    /// - Parameter row: The row.
    /// - Returns: `true` for a Gmail account's row.
    func usesLabels(_ row: MessageRow) -> Bool {
        row.mailboxId.flatMap { sidebar.account(owning: $0) }?.usesLabels ?? false
    }

    /// Open the Label picker for conversations of one Gmail account (`l`):
    /// the account's labels, with a check on those every conversation
    /// already has. Other accounts and mixed selections do nothing.
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - given: Where the command was given; `nil` for here and now.
    func openLabelPicker(for rows: [MessageRow], in given: CommandPlace? = nil) async {
        let accountIDs: Set<Int64> = accounts(of: rows)
        guard !rows.isEmpty, accountIDs.count == 1, let accountID = accountIDs.first,
            let index = sidebar.sections.firstIndex(where: { $0.id == accountID }),
            sidebar.sections[index].account.usesLabels
        else {
            return
        }
        let section: AccountSection = sidebar.sections[index]
        let service: MailService = self.service
        let threadIDs: [Int64] = rows.map(\.threadId)
        let place: CommandPlace = given ?? commandPlace(for: rows)
        guard isOpen(place.window) else {
            return
        }
        let checked: Set<Int64>
        let isWanted: Bool
        let question: UUID = questions.begin(in: place.window)
        do {
            checked = try await Background.run { () throws -> Set<Int64> in
                var common: Set<Int64>?
                for threadID in threadIDs {
                    let labels: Set<Int64> = Set(try service.threadLabels(threadId: threadID))
                    common = common.map { $0.intersection(labels) } ?? labels
                }
                return common ?? []
            }
            isWanted = questions.end(question)
        } catch {
            questions.end(question)
            notice = "\(MailCommand.label.title) failed: \(ErrorText.describe(error))"
            return
        }
        guard isWanted, !isCovered else {
            // Something else was opened meanwhile, or the window closed.
            return
        }
        movePicker = MovePickerModel(
            purpose: .label, rows: rows, accountID: accountID, accountName: section.name, accountIndex: index,
            destinations: MovePicker.labels(in: section, order: sidebar.order(of: accountID)), checked: checked, place: place)
    }

    /// Carry out what the open picker's Enter or click picked: move there (conversations or a folder),
    /// add the label (or take it off when every conversation has it), or
    /// create the folder or label first and then do the same with it.
    ///
    /// - Parameter choice: The row picked.
    /// - Returns: The task.
    @discardableResult
    func startChoice(_ choice: MovePickerModel.Choice) -> Task<Void, Never> {
        guard let picker = movePicker, acceptsClick(in: mainWindow) else {
            return Task {}
        }
        movePicker = nil
        if picker.folder != nil {
            // No mail that is listed changes: nothing waits for the server.
            return Task { await self.carryOut(choice, in: picker) }
        }
        let ids: Set<UInt64> = Set(picker.rows.map(\.id))
        return startChanging(movesCursor(removing: ids) ? .rows(ids) : .flags) { await self.carryOut(choice, in: picker) }
    }

    /// Carry out `startChoice`.
    ///
    /// - Parameter choice: The row picked.
    public func choose(_ choice: MovePickerModel.Choice) async {
        await startChoice(choice).value
    }

    /// Do what was picked.
    ///
    /// - Parameters:
    ///   - choice: The row picked.
    ///   - picker: The picker, closed by now.
    private func carryOut(_ choice: MovePickerModel.Choice, in picker: MovePickerModel) async {
        let place: CommandPlace = picker.place.now
        switch choice {
        case .destination(let destination):
            switch picker.purpose {
            case .move:
                await move(picker, to: destination)
            case .label:
                await setLabel(destination, on: picker.rows, remove: picker.isChecked(destination), in: place)
            case .folder(let folder):
                await moveFolder(folder, into: destination.mailboxID)
            }
        case .create(let name):
            guard picker.folder == nil else {
                // Nothing is created for a folder that is moved.
                return
            }
            guard let mailboxID = await createMailbox(named: name, accountID: picker.accountID) else {
                return
            }
            let created: MoveDestination = MoveDestination(mailboxID: mailboxID, title: name, icon: .folder)
            switch picker.purpose {
            case .move:
                await runBulk(.move(folder: name), on: picker.rows, destination: mailboxID, in: place)
            case .label:
                await setLabel(created, on: picker.rows, remove: false, in: place)
            case .folder:
                return
            }
        }
    }

    /// Add a label to conversations or take it off, with one undo.
    ///
    /// - Parameters:
    ///   - label: The label.
    ///   - rows: The conversations.
    ///   - remove: Whether to take it off.
    ///   - place: Where the picker was opened.
    private func setLabel(_ label: MoveDestination, on rows: [MessageRow], remove: Bool, in place: CommandPlace) async {
        if remove {
            // Conversations shown in the label's own list leave it.
            let leavesList: Bool = rows.allSatisfy { $0.mailboxId == label.mailboxID }
            await runBulk(
                .removeLabel(name: label.title, leavesList: leavesList), on: rows, destination: label.mailboxID, in: place)
        } else {
            await runBulk(.addLabel(name: label.title), on: rows, destination: label.mailboxID, in: place)
        }
    }

    /// Create a folder or label on the account's server and show it in the sidebar.
    ///
    /// - Parameters:
    ///   - name: The name as typed.
    ///   - accountID: The account.
    /// - Returns: The new mailbox's id, or `nil` after a failure (shown as a notice).
    private func createMailbox(named name: String, accountID: Int64) async -> Int64? {
        guard let email = sidebar.accounts.first(where: { $0.id == accountID })?.email else {
            return nil
        }
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        do {
            let created: Int64? = try await Background.run { () throws -> Int64? in
                guard let secret = secrets.secret(for: email) else {
                    return nil
                }
                return try service.createMailbox(accountId: accountID, secret: secret, name: name)
            }
            guard let created else {
                notice = "Create failed: no saved sign-in for \(email)"
                return nil
            }
            await sidebar.load()
            return created
        } catch {
            notice = "Create failed: \(ErrorText.describe(error))"
            return nil
        }
    }

    // MARK: Label chips

    /// Load a conversation's labels for its thread header (Gmail accounts only).
    ///
    /// - Parameter row: The open row.
    public func loadLabels(for row: MessageRow) async {
        guard usesLabels(row) else {
            return
        }
        let service: MailService = self.service
        let threadID: Int64 = row.threadId
        if let labels = try? await Background.run({ try service.threadLabels(threadId: threadID) }),
            labelsByThread[threadID] != labels
        {
            labelsByThread[threadID] = labels
        }
    }

    /// The label chips of a conversation's header (Figma "Reading view,
    /// labels" 332:41051): its labels' titles in sidebar order, without the
    /// mailbox the row is seen in (the meta line names that one).
    ///
    /// - Parameter row: The open row.
    /// - Returns: The titles ("Invoices", "Clients / Acme"); empty for other accounts.
    public func labelChips(for row: MessageRow) -> [String] {
        guard let section = sidebar.section(of: row), section.account.usesLabels, let labels = labelsByThread[row.threadId]
        else {
            return []
        }
        let shown: Set<Int64> = Set(labels).subtracting(row.mailboxId.map { [$0] } ?? [])
        return MovePicker.labels(in: section, order: sidebar.order(of: section.id))
            .filter { $0.mailboxID.map(shown.contains) ?? false }.map(\.title)
    }
}
