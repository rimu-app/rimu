import Foundation
import RimuCore

/// The threaded message list: expanding conversations into child rows and
/// opening a child (its conversation with that message expanded).
extension AppModel {
    /// Expand or collapse a conversation in place (its chevron), without
    /// selecting it; a selected child of a collapsed conversation gives the
    /// selection to its row.
    ///
    /// - Parameter rowID: The conversation's list row.
    public func toggleThread(_ rowID: UInt64) async {
        await startTogglingThread(rowID).value
    }

    /// Carry out `toggleThread` from the click: a collapsed row has the
    /// cursor at once.
    ///
    /// - Parameter rowID: The conversation's list row.
    /// - Returns: The task that reads the messages to list.
    @discardableResult
    func startTogglingThread(_ rowID: UInt64) -> Task<Void, Never> {
        guard list.isExpanded(rowID) else {
            return Task { await list.expand(rowID) }
        }
        noteChoice(.list)
        list.collapse(rowID)
        return Task {}
    }

    /// Open a child row: select it and show its conversation in the reading
    /// pane with that message expanded (and marked read), the others collapsed.
    ///
    /// - Parameters:
    ///   - rowID: The conversation's list row.
    ///   - messageID: The message.
    public func openChild(row rowID: UInt64, message messageID: UInt64) async {
        await show(rowID, markRead: true, child: messageID)
    }

    /// Whether Right or Left would act on the list now: in the mailbox tab
    /// with a row selected. Otherwise the key is left to the focused view
    /// (Full Keyboard Access, a control's own arrows).
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether the list takes it.
    public func usesThreadKey(_ key: ThreadKey) -> Bool {
        guard tabs.active == nil else {
            return false
        }
        switch list.selection {
        case .none:
            return false
        case .conversation, .child:
            switch key {
            case .expand, .collapse:
                return true
            }
        }
    }

    /// Right or Left from the main window's key monitor.
    ///
    /// - Parameter key: The key.
    /// - Returns: `false` in a mail tab (no list; the key goes on to the view), else `true`.
    @discardableResult
    public func handleThreadKey(_ key: ThreadKey) async -> Bool {
        guard tabs.active == nil else {
            return false
        }
        await startThreadKey(key).value
        return true
    }

    /// Carry out Right or Left from the key, once what was given before it is
    /// over: the row is the one the cursor is on then.
    ///
    /// - Parameter key: The key.
    /// - Returns: The task.
    @discardableResult
    func startThreadKey(_ key: ThreadKey) -> Task<Void, Never> {
        startInOrder(as: .next) { [self] _, turn in
            let task: Task<Void, Never> = beginThreadKey(key)
            turn?.arrive()
            return task
        }
    }

    /// Expand or collapse the conversation the cursor is on.
    ///
    /// - Parameter key: The key.
    /// - Returns: The task that loads what is shown.
    private func beginThreadKey(_ key: ThreadKey) -> Task<Void, Never> {
        guard tabs.active == nil, let selection = list.selection else {
            return Task {}
        }
        switch (key, selection) {
        case (.expand, .conversation(let rowID)):
            return Task { await list.expand(rowID) }
        case (.expand, .child):
            return Task {}
        case (.collapse, .conversation(let rowID)):
            list.collapse(rowID)
            return Task {}
        case (.collapse, .child(let rowID, _)):
            // The conversation row takes the cursor over from its child.
            list.collapse(rowID)
            let move: CursorMove = beginShow(rowID, markRead: true)
            return Task { await finish(move) }
        }
    }
}

/// Right or Left arrow in the main window's mailbox tab.
public enum ThreadKey: Equatable, Sendable {
    /// Right: expand the selected conversation.
    case expand
    /// Left: collapse it (from a child, also select the conversation row).
    case collapse
}
