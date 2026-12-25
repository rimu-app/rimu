import AppKit

/// What a click on a message list row does, decided from its modifier keys
/// and whether it is the second click of a double-click.
public enum RowClick {
    /// The outcome of a click on a row.
    public enum Action: Equatable, Sendable, CaseIterable {
        /// A plain click: show the row in the reading pane.
        case activate
        /// ⌘-click: add the row to the selection, or take it out.
        case toggleSelection
        /// ⇧-click: select the range from the cursor row to this one.
        case selectRange
        /// ⌥-click: open the row's conversation in a new tab.
        case openInTab
        /// A double-click: open the row's conversation in a window of its own.
        case openInWindow
    }

    /// The action for a click.
    ///
    /// ⌘ wins over ⇧, which wins over ⌥; only an unmodified click counts as
    /// a double-click, so quick selection clicks keep selecting. The first
    /// click of a double-click has already activated the row.
    ///
    /// - Parameters:
    ///   - clickCount: The mouse event's click count (1 for a single click).
    ///   - modifiers: The modifier keys held; other flags (Caps Lock) are ignored.
    /// - Returns: What the click does.
    public static func action(clickCount: Int, modifiers: NSEvent.ModifierFlags) -> Action {
        if modifiers.contains(.command) {
            return .toggleSelection
        }
        if modifiers.contains(.shift) {
            return .selectRange
        }
        if modifiers.contains(.option) {
            return .openInTab
        }
        return clickCount >= 2 ? .openInWindow : .activate
    }
}

extension AppModel {
    /// Carry out a click on a conversation row, moving the cursor and the
    /// selection at once, so that a key right after it acts on the row clicked.
    /// Commands that still wait for one before them are dropped (`CommandOrder.rowClicked`).
    ///
    /// - Parameters:
    ///   - id: The list row.
    ///   - action: What the click does.
    /// - Returns: The click's task, with what waits.
    @discardableResult
    public func startClick(_ id: UInt64, _ action: RowClick.Action) -> Task<Void, Never> {
        switch action {
        case .activate, .openInTab, .openInWindow:
            commandOrder.rowClicked(id, keepsSelection: false)
        case .toggleSelection, .selectRange:
            commandOrder.rowClicked(id, keepsSelection: true)
        }
        let move: CursorMove
        switch action {
        case .activate:
            clearSelection()
            if let row = list.rows.first(where: { $0.id == id }), isDraft(row) {
                list.select(id)
                return Task { await rowClicked(id, action) }
            }
            move = beginShow(id, markRead: true)
        case .toggleSelection:
            move = beginToggling(id)
        case .selectRange:
            move = beginSelectingRange(to: id)
        case .openInTab:
            // The next command is about the tab, which is not there yet.
            return startChanging(.place) { await self.rowClicked(id, action) }
        case .openInWindow:
            return Task { await rowClicked(id, action) }
        }
        return Task { await finish(move) }
    }

    /// Carry out a click on a child row, as `startClick` does for a conversation's.
    ///
    /// - Parameters:
    ///   - row: The conversation's list row.
    ///   - message: The child's message.
    ///   - action: What the click does.
    /// - Returns: The click's task, with what waits.
    @discardableResult
    public func startChildClick(row: UInt64, message: UInt64, _ action: RowClick.Action) -> Task<Void, Never> {
        switch action {
        case .activate, .selectRange:
            commandOrder.rowClicked(row, keepsSelection: false)
            clearSelection()
            if let child = list.children(of: row).first(where: { $0.id == message }), isDraft(child) {
                list.selectChild(row: row, message: message)
                return Task { await childClicked(row: row, message: message, action) }
            }
            let move: CursorMove = beginShow(row, markRead: true, child: message)
            return Task { await finish(move) }
        case .toggleSelection, .openInTab, .openInWindow:
            // These are about the conversation.
            return startClick(row, action)
        }
    }

    /// Carry out a click on a conversation row (or a search hit).
    ///
    /// - Parameters:
    ///   - id: The list row.
    ///   - action: What the click does.
    public func rowClicked(_ id: UInt64, _ action: RowClick.Action) async {
        switch action {
        case .activate:
            await activate(id)
        case .toggleSelection:
            await toggleSelection(id)
        case .selectRange:
            await selectRange(to: id)
        case .openInTab:
            await openInNewTab(id)
        case .openInWindow:
            await openInWindow(id)
        }
    }

    /// Carry out a click on a child row of an expanded conversation. A child
    /// row cannot be multi-selected: ⌘-click selects its conversation, and
    /// ⇧-click opens it like a plain click. A tab or window shows the whole
    /// conversation.
    ///
    /// - Parameters:
    ///   - row: The conversation's list row.
    ///   - message: The child's message.
    ///   - action: What the click does.
    public func childClicked(row: UInt64, message: UInt64, _ action: RowClick.Action) async {
        switch action {
        case .activate, .selectRange:
            await activateChild(row: row, message: message)
        case .toggleSelection:
            await toggleSelection(row)
        case .openInTab:
            await openInNewTab(row)
        case .openInWindow:
            await openInWindow(row)
        }
    }
}
