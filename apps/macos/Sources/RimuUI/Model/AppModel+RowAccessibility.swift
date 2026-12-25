import CoreGraphics
import Foundation
import RimuCore

/// The list rows' accessibility actions: what a row offers VoiceOver and
/// carrying an action out on that row, whatever is selected. Actions go the
/// right-click menu's way (`chooseRowMenu`), aimed at the one row.
extension AppModel {
    /// The named actions a row offers: the row menu's Archive, Move to
    /// Trash or Delete for Good, Move to Spam or Not Spam, Star or Unstar, Snooze or Unsnooze,
    /// Mark as Read or Unread (Cancel send for an Outbox row), only those
    /// enabled for that row alone.
    ///
    /// - Parameter subject: The row.
    /// - Returns: The items, in `RowAccessibility.actionOrder`; none for a row
    ///   that has no menu (a draft, a message going out, a row that is gone).
    public func rowAccessibilityActions(for subject: RowMenuSubject) -> [RowMenuItem] {
        guard let (_, entries) = accessibilityMenu(for: subject) else {
            return []
        }
        switch subject {
        case .folder, .smartMailbox:
            // A sidebar row offers every enabled line of its menu, in the menu's order.
            return RowAccessibility.enabledItems(of: entries)
        case .conversation, .child, .outgoing, .savedSearch:
            return RowAccessibility.actions(from: entries)
        }
    }

    /// Carry out a named action on one row, as its right-click menu would
    /// with the click on that row alone: a row in a selection acts by itself,
    /// and the cursor and the selection stay. Snooze opens its menu at `point`.
    ///
    /// - Parameters:
    ///   - item: The action.
    ///   - subject: The row.
    ///   - point: Where a menu it opens goes, in the window's coordinates (top-left origin).
    public func performRowAccessibilityAction(_ item: RowMenuItem, on subject: RowMenuSubject, at point: CGPoint) async {
        await startRowAccessibilityAction(item, on: subject, at: point).value
    }

    /// Carry out `performRowAccessibilityAction` as a click in the row's menu does (`startRowMenu`).
    ///
    /// - Parameters:
    ///   - item: The action.
    ///   - subject: The row.
    ///   - point: Where a menu it opens goes.
    /// - Returns: The task.
    @discardableResult
    func startRowAccessibilityAction(
        _ item: RowMenuItem, on subject: RowMenuSubject, at point: CGPoint
    ) -> Task<Void, Never> {
        guard acceptsClick(inMessageWindow: nil), let (target, entries) = accessibilityMenu(for: subject),
            entries.contains(.item(item, enabled: true))
        else {
            return Task {}
        }
        rowMenu = RowMenuState(target: target, entries: entries, point: point, highlighted: nil)
        return startRowMenu(rowMenuPress(item))
    }

    /// The default accessibility action of a row: what a plain click does.
    ///
    /// - Parameter subject: The row.
    public func activateRow(_ subject: RowMenuSubject) async {
        await startActivating(subject).value
    }

    /// Carry out `activateRow` as the click itself does.
    ///
    /// - Parameter subject: The row.
    /// - Returns: The task.
    @discardableResult
    func startActivating(_ subject: RowMenuSubject) -> Task<Void, Never> {
        switch subject {
        case .conversation(let id):
            return startClick(id, .activate)
        case .child(let row, let message):
            return startChildClick(row: row, message: message, .activate)
        case .outgoing(let id):
            commandOrder.dropWaiting()
            outbox.select(id)
            return Task {}
        case .savedSearch, .folder, .smartMailbox:
            // Sidebar rows activate as their own buttons do.
            return Task {}
        }
    }

    /// The menu a row would have if it were right-clicked on its own.
    ///
    /// - Parameter subject: The row.
    /// - Returns: The target and the lines, or `nil` when the row has no menu.
    private func accessibilityMenu(for subject: RowMenuSubject) -> (RowMenuTarget, [RowMenuEntry])? {
        switch subject {
        case .conversation(let id):
            guard let row = list.rows.first(where: { $0.id == id }), !isDraft(row) else {
                return nil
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
        case .savedSearch:
            return nil
        case .folder(let folder):
            let entries: [RowMenuEntry] = folderMenuEntries(for: folder)
            return entries.isEmpty ? nil : (.folder(folder), entries)
        case .smartMailbox(let kind):
            return (.smartMailbox(kind), smartMailboxMenuEntries(for: kind))
        }
    }
}
