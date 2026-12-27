import CoreGraphics
import Foundation
import RimuCore

/// The message list's right-click menu: opening it for the clicked row (or
/// the selection the click was in), its keys, and carrying out an item.
extension AppModel {
    // MARK: Opening

    /// A right-click on a list row: open the menu there, or close the open
    /// one when the row has none. The row is not opened and the cursor and
    /// the selection stay as they are.
    ///
    /// - Parameters:
    ///   - subject: The clicked row.
    ///   - point: The click, in the window's coordinates (top-left origin).
    public func openRowMenu(_ subject: RowMenuSubject, at point: CGPoint) {
        if case .folder(let folder) = subject {
            // The sidebar shows in a mail tab too.
            openFolderMenu(folder, at: point)
            return
        }
        if case .smartMailbox(let kind) = subject {
            openSmartMailboxMenu(kind, at: point)
            return
        }
        guard tabs.active == nil, !palette.isOpen, !tabs.isMenuOpen, movePicker == nil, sortMenu == nil,
            acceptsClick(in: mainWindow), let (target, entries) = rowMenuContent(for: subject)
        else {
            rowMenu = nil
            return
        }
        rowMenu = RowMenuState(target: target, entries: entries, point: point, highlighted: nil)
    }

    /// Close the menu without choosing (Esc, a click outside).
    public func closeRowMenu() {
        rowMenu = nil
    }

    /// The row the open menu is for, which the list marks with the accent
    /// ring; `nil` for a selection (its rows are already marked).
    public var rowMenuRing: RowMenuSubject? {
        guard let target = rowMenu?.target else {
            return nil
        }
        switch target {
        case .conversation(let id):
            return .conversation(id)
        case .child(let row, let message):
            return .child(row: row, message: message)
        case .outgoing(let id):
            return .outgoing(id)
        case .savedSearch(let id):
            return .savedSearch(id)
        case .folder(let folder):
            return .folder(folder)
        case .smartMailbox(let kind):
            return .smartMailbox(kind)
        case .selection:
            return nil
        }
    }

    /// What a right-click on a row acts on, and the menu's lines.
    ///
    /// - Parameter subject: The clicked row.
    /// - Returns: The target and lines, or `nil` when the row has no menu: it
    ///   is gone, a draft, or an Outbox message that is going out.
    private func rowMenuContent(for subject: RowMenuSubject) -> (RowMenuTarget, [RowMenuEntry])? {
        switch subject {
        case .conversation(let id):
            guard let row = list.rows.first(where: { $0.id == id }), !isDraft(row) else {
                return nil
            }
            if list.multi.count >= 2, list.multi.contains(id) {
                let selected: [MessageRow] = list.selectedRows
                return (
                    .selection(selected.map(\.id)),
                    selectionEntries(selected)
                )
            }
            return (.conversation(id), conversationEntries(row))
        case .child(let rowID, let messageID):
            guard let row = list.rows.first(where: { $0.id == rowID }),
                let message = list.children(of: rowID).first(where: { $0.id == messageID }), !isDraft(message)
            else {
                return nil
            }
            return (.child(row: rowID, message: messageID), conversationEntries(row))
        case .outgoing(let id):
            guard list.source == .outbox, let entry = outbox.entries.first(where: { $0.id == id }),
                RowMenu.outgoingHasMenu(outboxPhase(entry))
            else {
                return nil
            }
            return (.outgoing(id), RowMenu.outgoing)
        case .savedSearch, .folder, .smartMailbox:
            // The sidebar opens its own menus (`openSavedSearchMenu`, `openFolderMenu`, `openSmartMailboxMenu`): it shows in a mail tab too.
            return nil
        }
    }

    /// The lines for one conversation row.
    ///
    /// - Parameter row: The row.
    /// - Returns: The lines.
    func conversationEntries(_ row: MessageRow) -> [RowMenuEntry] {
        let spam: (action: SpamAction, enabled: Bool) = SpamAction.resolve(rows: [row], in: sidebar.sections)
        let snooze: (action: SnoozeAction, enabled: Bool) = SnoozeAction.resolve(rows: [row], in: sidebar.sections)
        return RowMenu.conversation(
            isRead: row.isRead, isStarred: row.isStarred, usesLabels: usesLabels(row),
            delete: isInTrash(row) ? .forGood : .toTrash, spam: spam.action,
            spamEnabled: spam.enabled, snooze: snooze.action, snoozeEnabled: snooze.enabled,
            sender: senderBlockItem(for: row))
    }

    /// The lines for several selected conversations.
    ///
    /// - Parameter selected: The selected rows.
    /// - Returns: The lines.
    private func selectionEntries(_ selected: [MessageRow]) -> [RowMenuEntry] {
        let spam: (action: SpamAction, enabled: Bool) = SpamAction.resolve(rows: selected, in: sidebar.sections)
        let snooze: (action: SnoozeAction, enabled: Bool) = SnoozeAction.resolve(rows: selected, in: sidebar.sections)
        return RowMenu.selection(
            bulkState, showsLabel: selected.contains(where: usesLabels),
            delete: selected.allSatisfy(isInTrash) ? .forGood : .toTrash, spam: spam.action, spamEnabled: spam.enabled,
            snooze: snooze.action, snoozeEnabled: snooze.enabled)
    }

    // MARK: Keys

    /// The pointer moved over a line.
    ///
    /// - Parameter index: The line.
    public func highlightRowMenu(_ index: Int) {
        guard let menu = rowMenu, menu.entries.indices.contains(index), RowMenu.canChoose(menu.entries[index]) else {
            return
        }
        rowMenu?.highlighted = index
    }

    /// Up or Down in the open menu.
    ///
    /// - Parameter delta: +1 for Down, -1 for Up.
    public func moveRowMenuHighlight(by delta: Int) {
        guard let menu = rowMenu else {
            return
        }
        rowMenu?.highlighted = RowMenu.highlight(after: menu.highlighted, by: delta, in: menu.entries)
    }

    /// Return in the open menu: the highlighted item with what it acts on,
    /// taken now; the pointer may highlight another one before its task runs.
    ///
    /// - Returns: The press, or `nil` when nothing that can be chosen is highlighted.
    public func highlightedRowMenuPress() -> RowMenuPress? {
        guard let menu = rowMenu, let index = menu.highlighted, menu.entries.indices.contains(index) else {
            return nil
        }
        switch menu.entries[index] {
        case .item(let item, _):
            return rowMenuPress(item)
        case .separator, .reason:
            return nil
        }
    }

    /// Carry out the item highlighted now, if any.
    public func runHighlightedRowMenuItem() async {
        await chooseRowMenu(highlightedRowMenuPress())
    }

    // MARK: Choosing

    /// An item of the open menu with what it acts on, taken when it is chosen.
    ///
    /// - Parameter item: The item.
    /// - Returns: The press; `nil` for a disabled item or one the menu does not show.
    public func rowMenuPress(_ item: RowMenuItem) -> RowMenuPress? {
        guard let menu = rowMenu, menu.entries.contains(.item(item, enabled: true)) else {
            return nil
        }
        return RowMenuPress(item: item, menuID: menu.id, target: menu.target, origin: rowMenuReplyOrigin())
    }

    /// Carry out an item of the open menu and close it (`rowMenuPress`).
    ///
    /// - Parameter item: The item.
    public func chooseRowMenu(_ item: RowMenuItem) async {
        await chooseRowMenu(rowMenuPress(item))
    }

    /// Carry out what was chosen in the open menu and close it. Nothing
    /// happens once that menu was closed, also when one was opened again,
    /// on the same row or another.
    ///
    /// - Parameter press: The item and what it acts on; `nil` does nothing.
    public func chooseRowMenu(_ press: RowMenuPress?) async {
        await startRowMenu(press).value
    }

    /// Carry out `chooseRowMenu` from the click or key: the menu closes at
    /// once, and commands given from now on wait for what the item changes.
    ///
    /// - Parameter press: The item and what it acts on; `nil` does nothing.
    /// - Returns: The task.
    @discardableResult
    func startRowMenu(_ press: RowMenuPress?) -> Task<Void, Never> {
        guard let press, let menu = rowMenu, menu.id == press.menuID,
            menu.entries.contains(.item(press.item, enabled: true)), acceptsClick(in: mainWindow)
        else {
            return Task {}
        }
        rowMenu = nil
        if press.item == .markRead || press.item == .markUnread {
            noteMarks(rows(of: menu.target))
        }
        if press.item == .openInNewTab || press.item == .openInWindow {
            noteChoice(.front)
        }
        let messages: Set<UInt64> = Set(rows(of: menu.target).map(\.id))
        let opened: OpenedRow? = rows(of: menu.target).first.flatMap { rowToOpen($0.id) }
        // Taken before the menu's rows can change.
        let window: MailWindow = mainWindow
        let question: UUID? = opensQuestion(press.item, on: menu.target) ? questions.begin(in: window) : nil
        /// Begin what the item does.
        func begin() -> Task<Void, Never> {
            startChanging(change(by: press.item, on: menu.target), messages: messages.isEmpty ? nil : messages) {
                await self.ask(question) { await self.carryOut(press, of: menu, in: window, opening: opened) }
            }
        }
        return opensEditor(press.item) ? startOpeningEditor { begin() } : begin()
    }

    /// Whether an item opens an editor: the keys after it are typed (`EditorsAhead`).
    ///
    /// - Parameter item: The item.
    /// - Returns: `false` for every other item.
    private func opensEditor(_ item: RowMenuItem) -> Bool {
        switch item {
        case .reply, .replyAll, .forward:
            return true
        case .openInNewTab, .openInWindow, .markRead, .markUnread, .star, .unstar, .archive, .trash, .deleteForGood,
            .emptyTrash, .spam, .notSpam, .snooze, .unsnooze, .move, .label, .cancelSend, .print, .saveMessage,
            .showHeaders, .showRawMessage, .renameSavedSearch, .removeSavedSearch, .markAllRead, .newLabelInside,
            .newFolderInside, .newLabel, .newFolder, .renameFolder, .moveFolder, .deleteFolder, .sortLabels, .tryAgain, .signInAgain,
            .blockSender, .unblockSender:
            return false
        }
    }

    /// Whether an item ends with a question, a picker or a name field on
    /// screen: the keys after it are meant for that.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - target: What the menu was for.
    /// - Returns: `false` for one that acts at once.
    private func opensQuestion(_ item: RowMenuItem, on target: RowMenuTarget) -> Bool {
        switch item {
        case .emptyTrash, .deleteFolder, .label, .move, .snooze, .renameSavedSearch, .newLabelInside, .newFolderInside,
            .newLabel, .newFolder, .renameFolder, .moveFolder:
            return true
        case .trash, .deleteForGood:
            return rows(of: target).allSatisfy(isInTrash)
        case .reply, .replyAll, .forward, .openInNewTab, .openInWindow, .markRead, .markUnread, .star, .unstar, .archive,
            .spam, .notSpam, .unsnooze, .cancelSend, .print, .saveMessage, .showHeaders, .showRawMessage, .markAllRead,
            .removeSavedSearch, .blockSender, .unblockSender, .sortLabels, .tryAgain, .signInAgain:
            return false
        }
    }

    /// What an item changes for the commands given after it.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - target: What the menu was for.
    /// - Returns: The change; `nil` when they need not wait.
    private func change(by item: RowMenuItem, on target: RowMenuTarget) -> TargetChange? {
        let ids: Set<UInt64> = Set(rows(of: target).map(\.id))
        switch item {
        case .openInNewTab:
            return ids.isEmpty ? nil : .place
        case .archive, .trash, .deleteForGood, .spam, .notSpam, .snooze, .unsnooze, .move, .label:
            // Rows beside the cursor's go without it: only Undo waits.
            return movesCursor(removing: ids) ? .rows(ids) : .flags
        case .cancelSend:
            return .rows([])
        case .markRead, .markUnread, .star, .unstar, .markAllRead, .blockSender, .unblockSender, .removeSavedSearch, .sortLabels:
            return .flags
        case .reply, .replyAll, .forward, .openInWindow, .emptyTrash, .print, .saveMessage, .showHeaders, .showRawMessage,
            .renameSavedSearch, .newLabelInside, .newFolderInside, .newLabel, .newFolder, .renameFolder, .moveFolder, .deleteFolder,
            .tryAgain, .signInAgain:
            return nil
        }
    }

    /// Do what was chosen in a menu.
    ///
    /// - Parameters:
    ///   - press: The item and what it acts on.
    ///   - menu: The menu, closed by now.
    ///   - window: The main window as it was open at the click.
    ///   - opened: Its row at the click, to open in a tab or a window.
    private func carryOut(
        _ press: RowMenuPress, of menu: RowMenuState, in window: MailWindow, opening opened: OpenedRow?
    ) async {
        let origin: ReplyOrigin = press.origin
        let target: RowMenuTarget = menu.target
        // The menu hangs from the mailbox tab's list, whichever tab is in front.
        let place: CommandPlace = CommandPlace(tab: nil, source: list.source, window: window)
        switch press.item {
        case .reply:
            await answer(origin, with: .reply)
        case .replyAll:
            await answer(origin, with: .replyAll)
        case .forward:
            await answer(origin, with: .forward)
        case .openInNewTab:
            if let opened {
                await openInNewTab(opened)
            }
        case .openInWindow:
            if let opened {
                await openInWindow(opened)
            }
        case .markRead:
            await act(.markRead, command: .markRead, on: target, in: place)
        case .markUnread:
            await act(.markUnread, command: .markUnread, on: target, in: place)
        case .star:
            await act(.star, command: .toggleStar, on: target, in: place)
        case .unstar:
            await act(.unstar, command: .toggleStar, on: target, in: place)
        case .archive:
            await act(.archive, command: .archive, on: target, in: place)
        case .trash, .deleteForGood:
            await actTrash(on: target, in: place)
        case .emptyTrash:
            if let scope = mailboxScope(of: target) {
                await askToEmptyTrash(scope, in: place.window)
            }
        case .spam, .notSpam:
            if isOpenRow(target) {
                await perform(.spam, on: openRowTarget(in: place))
            } else {
                await performBulkSpam(on: rows(of: target), in: place)
            }
        case .snooze, .unsnooze:
            // The Snooze menu opens where this menu was.
            await performSnooze(on: rows(of: target), place: .point(menu.point), in: place)
        case .blockSender:
            if let row = rows(of: target).first, let address = blockableSender(of: row) {
                await setSenderBlocked(address, blocked: true)
            }
        case .unblockSender:
            if let row = rows(of: target).first, let address = blockableSender(of: row) {
                await setSenderBlocked(address, blocked: false)
            }
        case .move:
            openMovePicker(for: rows(of: target), in: place)
        case .label:
            await openLabelPicker(for: rows(of: target), in: place)
        case .cancelSend:
            switch target {
            case .outgoing(let id):
                await cancelOutgoing(id)
            case .conversation, .child, .selection, .savedSearch, .folder, .smartMailbox:
                return
            }
        case .print:
            await printRow(of: target)
        case .saveMessage:
            await saveMessageRow(of: target)
        case .showHeaders:
            await showSourceRow(of: target, view: .headers)
        case .showRawMessage:
            await showSourceRow(of: target, view: .raw)
        case .renameSavedSearch:
            if let id = savedSearchMenuTarget(target) {
                renameSavedSearch(id)
            }
        case .removeSavedSearch:
            if let id = savedSearchMenuTarget(target) {
                await removeSavedSearch(id)
            }
        case .markAllRead:
            if let scope = mailboxScope(of: target) {
                await markAllRead(in: scope)
            }
        case .newLabelInside, .newFolderInside, .newLabel, .newFolder, .renameFolder, .moveFolder, .deleteFolder,
            .sortLabels, .tryAgain, .signInAgain:
            if case .folder(let folder) = target {
                await chooseFolderMenu(press.item, on: folder)
            }
        }
    }

    /// The conversations a target stands for, as they are listed now.
    ///
    /// - Parameter target: The menu's target.
    /// - Returns: The rows still in the list (a child's is its conversation); none for the Outbox.
    private func rows(of target: RowMenuTarget) -> [MessageRow] {
        switch target {
        case .conversation(let id), .child(let id, _):
            return list.rows.filter { $0.id == id }
        case .selection(let ids):
            let wanted: Set<UInt64> = Set(ids)
            return list.rows.filter { wanted.contains($0.id) }
        case .outgoing, .savedSearch, .folder, .smartMailbox:
            return []
        }
    }

    /// The saved search a target stands for.
    ///
    /// - Parameter target: The menu's target.
    /// - Returns: Its id, or `nil` for a list row's menu.
    private func savedSearchMenuTarget(_ target: RowMenuTarget) -> Int64? {
        switch target {
        case .savedSearch(let id):
            return id
        case .conversation, .child, .selection, .outgoing, .folder, .smartMailbox:
            return nil
        }
    }

    /// Whether a target is the conversation open in the reading pane, with
    /// no other selection: its items then run the keys' own commands.
    ///
    /// - Parameter target: The menu's target.
    /// - Returns: `true` for the open cursor row.
    private func isOpenRow(_ target: RowMenuTarget) -> Bool {
        switch target {
        case .conversation(let id):
            return listSelection == nil && list.selection == .conversation(id) && reader.state.row?.id == id
        case .child, .selection, .outgoing, .savedSearch, .folder, .smartMailbox:
            return false
        }
    }

    /// What an item chosen for the open row acts on (`isOpenRow`): that row
    /// in the mailbox tab, also when another tab or a window is in front.
    ///
    /// - Parameter place: Where the item was chosen.
    /// - Returns: The target.
    private func openRowTarget(in place: CommandPlace) -> CommandTarget {
        CommandTarget(row: list.selectedRow, selection: nil, place: place, outgoingID: nil)
    }

    /// What Reply, Reply All or Forward in the open menu answers: on the
    /// open row what `r` / `a` / `f` do there (the quick reply); on any
    /// other row, or a child row, its message, in a compose window,
    /// without opening the row.
    ///
    /// - Returns: What it answers; nothing without a menu or its row.
    public func rowMenuReplyOrigin() -> ReplyOrigin {
        guard let target = rowMenu?.target else {
            return .nothing
        }
        if isOpenRow(target) {
            // The list's own reader, whichever tab is in front.
            guard var place = quickReplyPlace(in: reader) else {
                return .nothing
            }
            place.isNamed = true
            return .conversation(place)
        }
        guard !rows(of: target).isEmpty else {
            return .nothing
        }
        switch target {
        case .conversation(let id):
            return .message(id)
        case .child(_, let message):
            return .message(message)
        case .selection, .outgoing, .savedSearch, .folder, .smartMailbox:
            return .nothing
        }
    }

    /// Reply, Reply All or Forward chosen in a row's menu.
    ///
    /// - Parameters:
    ///   - origin: What it answers.
    ///   - command: `.reply`, `.replyAll` or `.forward`.
    private func answer(_ origin: ReplyOrigin, with command: MailCommand) async {
        switch origin {
        case .conversation:
            await perform(command, from: origin)
        case .message(let id):
            if command == .forward {
                await forward(id)
            } else {
                await reply(to: id, all: command == .replyAll)
            }
        case .nothing:
            return
        }
    }

    /// Move to Trash or Delete for Good…: on the open row the key's own
    /// command; on any other row or a selection, by where those rows are.
    ///
    /// - Parameters:
    ///   - target: The menu's target.
    ///   - place: Where the menu hangs.
    private func actTrash(on target: RowMenuTarget, in place: CommandPlace) async {
        if isOpenRow(target) {
            await perform(.trash, on: openRowTarget(in: place))
            return
        }
        let rows: [MessageRow] = rows(of: target)
        if !rows.isEmpty {
            await trashOrDelete(rows, in: place)
        }
    }

    /// Archive, a read or a star change: on the open row the
    /// key's own command; on any other row or a selection the bulk action
    /// over those rows (one row keeps the single wording, "Archived"), each
    /// as what the list has it stand for.
    ///
    /// - Parameters:
    ///   - action: The bulk action.
    ///   - command: The key's command.
    ///   - target: The menu's target.
    ///   - place: Where the item was chosen.
    private func act(_ action: BulkAction, command: MailCommand, on target: RowMenuTarget, in place: CommandPlace) async {
        if isOpenRow(target) {
            await perform(command, on: openRowTarget(in: place))
            return
        }
        let rows: [MessageRow] = rows(of: target)
        guard !rows.isEmpty else {
            return
        }
        await runBulk(action, on: rows, in: place)
    }
}
