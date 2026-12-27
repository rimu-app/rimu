import Foundation
import RimuCore

/// Going on after mail was moved from search results. Most searches look in
/// every folder, so the message is usually found where it is now, and its row stays.
extension AppModel {
    /// Open the next result, and ask the search again about the rows moved:
    /// those it does not find any more leave the list. With nothing to go on
    /// to, the cursor and the open message stay while the row does. The rows
    /// moved leave the selection, as they do in a mailbox.
    ///
    /// The next command begins once the rows are settled, so that it never
    /// acts on, or steps to, one that is about to leave.
    ///
    /// - Parameters:
    ///   - done: The rows moved.
    ///   - scope: What each stood for.
    ///   - actions: The core's actions.
    ///   - movesCursor: Whether the cursor goes on; `false` for rows that
    ///     were neither open nor selected (the right-click menu's).
    ///   - arrives: Whether the commands that wait can go on afterwards.
    func goOnInSearch(
        after done: [MessageRow], of scope: RowScope, by actions: [Int64], movesCursor: Bool, arrives: Bool = true
    ) async {
        let doneIDs: Set<UInt64> = Set(done.map(\.id))
        // One can be selected with a row that was chosen while it was being moved.
        list.multi.drop(doneIDs)
        let moved: Set<UInt64> = list.rowsChanged(with: done, of: scope)
        list.noteMoved(moved, with: done, by: actions)
        let next: UInt64? = movesCursor ? list.nextAfterRemoving(doneIDs) : nil
        let opening: CursorMove = next.map { beginShow($0, markRead: true, isChoice: false) } ?? .nothing
        let settling: Task<Void, Never> = Task { await settleInSearch(moved, arrives: arrives) }
        await finish(opening)
        await settling.value
    }

    /// Ask the search again about rows whose folders changed. When the row
    /// under the cursor left the list, the next one opens.
    ///
    /// - Parameters:
    ///   - changed: The rows (`MessageListModel.rowsChanged`).
    ///   - arrives: Whether the commands that wait can go on afterwards.
    func settleInSearch(_ changed: Set<UInt64>, arrives: Bool) async {
        let loss: CursorLoss? = await list.settle(changed)
        var opening: CursorMove = .nothing
        if let loss, list.selectedID == nil, reader.state.row?.id == loss.row {
            opening = beginShow(loss.next, markRead: true, isChoice: false)
        } else if let row = list.selectedRow {
            labelRevision += 1
            reader.refresh(row)
        }
        if arrives {
            runningTurn?.arrive()
        }
        await finish(opening)
    }
}
