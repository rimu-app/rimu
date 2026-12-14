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
        if list.isExpanded(rowID) {
            list.collapse(rowID)
        } else {
            await list.expand(rowID)
        }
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
        switch key {
        case .expand:
            await expandSelectedThread()
        case .collapse:
            await collapseSelectedThread()
        }
        return true
    }

    /// Right arrow: expand the selected conversation; nothing for a child or a single message.
    public func expandSelectedThread() async {
        guard case .conversation(let rowID) = list.selection else {
            return
        }
        await list.expand(rowID)
    }

    /// Left arrow: collapse the selected conversation; from a child, collapse
    /// its conversation and select (open) the conversation row.
    public func collapseSelectedThread() async {
        switch list.selection {
        case .none:
            return
        case .conversation(let rowID):
            list.collapse(rowID)
        case .child(let rowID, _):
            list.collapse(rowID)
            await open(rowID)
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
