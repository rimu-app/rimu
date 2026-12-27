import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The pure parts of multiple selection (Figma "14 · Multiple selection"):
/// the selection model, the bulk wording and labels, and the Move picker's
/// destinations.
final class ListSelectionTests: XCTestCase {
    /// Rows 1…6 in list order.
    private let rows: [UInt64] = [1, 2, 3, 4, 5, 6]

    // MARK: ListSelection

    /// ⌘-click and x toggle; the first toggle takes the cursor row along.
    func testToggle() {
        var selection: ListSelection = ListSelection()
        selection.toggle(3, cursor: 1)
        XCTAssertEqual(selection.ordered(in: rows), [1, 3], "the cursor row joins the first toggle")
        selection.toggle(1, cursor: 1)
        XCTAssertEqual(selection.ordered(in: rows), [3])
        selection.toggle(3, cursor: 1)
        XCTAssertTrue(selection.isEmpty)
        selection.toggle(2, cursor: 2)
        XCTAssertEqual(selection.ordered(in: rows), [2], "x on the cursor row alone selects it")
    }

    /// ⇧-click selects the range from the cursor to the clicked row.
    func testRange() {
        var selection: ListSelection = ListSelection()
        selection.selectRange(from: 2, to: 5, rows: rows)
        XCTAssertEqual(selection.ordered(in: rows), [2, 3, 4, 5])
        selection.selectRange(from: 2, to: 1, rows: rows)
        XCTAssertEqual(selection.ordered(in: rows), [1, 2], "upwards too; the range replaces")
    }

    /// ⇧j / ⇧k extend from the anchor; moving back shrinks.
    func testExtendAndShrink() {
        var selection: ListSelection = ListSelection()
        var cursor: UInt64? = 2
        cursor = selection.extend(cursor: cursor, by: 1, rows: rows)
        XCTAssertEqual(cursor, 3)
        cursor = selection.extend(cursor: cursor, by: 1, rows: rows)
        XCTAssertEqual(selection.ordered(in: rows), [2, 3, 4])
        cursor = selection.extend(cursor: cursor, by: -1, rows: rows)
        XCTAssertEqual(cursor, 3)
        XCTAssertEqual(selection.ordered(in: rows), [2, 3], "moving back shrinks")
        cursor = selection.extend(cursor: cursor, by: -1, rows: rows)
        cursor = selection.extend(cursor: cursor, by: -1, rows: rows)
        XCTAssertEqual(selection.ordered(in: rows), [1, 2], "past the anchor it grows the other way")
        XCTAssertEqual(selection.extend(cursor: 1, by: -1, rows: rows), 1, "stops at the top")
    }

    /// ⌘A, Esc, and pruning rows that left the list.
    func testSelectAllClearPrune() {
        var selection: ListSelection = ListSelection()
        selection.selectAll(rows)
        XCTAssertEqual(selection.count, 6)
        selection.prune([2, 4, 9])
        XCTAssertEqual(selection.ordered(in: [2, 4, 9]), [2, 4])
        selection.clear()
        XCTAssertTrue(selection.isEmpty)
        XCTAssertNil(selection.anchor)
    }

    /// With nothing unread above, the cursor goes to the row after the last removed one.
    func testCursorAfterRemoval() {
        XCTAssertEqual(ListSelection.cursorAfterRemoving([2, 4], from: rows, unread: []), 5)
        XCTAssertEqual(ListSelection.cursorAfterRemoving([5, 6], from: rows, unread: []), 4, "nothing after: the row before")
        XCTAssertNil(ListSelection.cursorAfterRemoving(Set(rows), from: rows, unread: []))
        XCTAssertEqual(ListSelection.cursorAfterRemoving([3], from: rows, unread: [5, 6]), 4, "unread mail below does not pull the cursor up")
        XCTAssertEqual(ListSelection.cursorAfterRemoving([2, 4], from: rows, unread: [3]), 5, "unread between the removed rows is not above them")
    }

    /// While an unread row remains above, the cursor steps up to the row just
    /// above the removed ones (mail is read from the bottom up).
    func testCursorStepsUpWhileUnreadRemainsAbove() {
        XCTAssertEqual(ListSelection.cursorAfterRemoving([4], from: rows, unread: [3]), 3)
        XCTAssertEqual(ListSelection.cursorAfterRemoving([4], from: rows, unread: [1]), 3, "one step up, not a jump to the unread row")
        XCTAssertEqual(ListSelection.cursorAfterRemoving([3, 5], from: rows, unread: [1, 6]), 2, "above the topmost removed row")
        XCTAssertEqual(ListSelection.cursorAfterRemoving([1], from: rows, unread: [1, 2]), 2, "the top row has nothing above")
        XCTAssertEqual(ListSelection.cursorAfterRemoving([4], from: rows, unread: [4]), 5, "the removed row itself does not count")
    }

    // MARK: Wording

    /// Undo bar and Activity wording, plural and singular.
    func testBulkWording() {
        XCTAssertEqual(BulkAction.archive.label(count: 3), "Archived 3 conversations")
        XCTAssertEqual(BulkAction.archive.label(count: 1), "Archived")
        XCTAssertEqual(BulkAction.trash.label(count: 3), "Moved 3 conversations to Trash")
        XCTAssertEqual(BulkAction.trash.label(count: 1), "Moved to Trash")
        XCTAssertEqual(BulkAction.move(folder: "Invoices").label(count: 3), "Moved 3 conversations to Invoices")
        XCTAssertEqual(BulkAction.move(folder: "Invoices").label(count: 1), "Moved to Invoices")
        XCTAssertEqual(BulkAction.markRead.label(count: 3), "Marked 3 as read")
        XCTAssertEqual(BulkAction.markUnread.label(count: 3), "Marked 3 as unread")
        XCTAssertEqual(BulkAction.star.label(count: 3), "Starred 3")
        XCTAssertEqual(BulkAction.unstar.label(count: 3), "Unstarred 3")
        XCTAssertEqual(BulkAction.markRead.label(count: 1), "Marked read")
        XCTAssertEqual(BulkAction.star.label(count: 1), "Starred")
        XCTAssertEqual(BulkActionsState.title(count: 3), "3 conversations selected")
        XCTAssertEqual(MovePicker.prompt(count: 1), "Move 1 conversation to…")
        XCTAssertEqual(MovePicker.prompt(count: 3), "Move 3 conversations to…")
    }

    /// A row with flags and a mailbox.
    ///
    /// - Parameters:
    ///   - id: The row.
    ///   - read: Read.
    ///   - starred: Starred.
    ///   - mailbox: Its mailbox.
    /// - Returns: The row.
    private func row(_ id: UInt64, read: Bool, starred: Bool, mailbox: Int64 = 10) -> MessageRow {
        MessageRow(
            id: id, threadId: Int64(id), date: nil, subject: "s", fromName: nil, fromEmail: nil, preview: "",
            hasAttachments: false, isRead: read, isStarred: starred, snippet: [], mailboxId: mailbox, threadCount: 1, meaningOnly: false)
    }

    /// The buttons flip to Mark unread / Unstar when every row already is; Move needs one account.
    func testBulkButtons() {
        let mixed: BulkActionsState = BulkActionsState(
            rows: [row(1, read: true, starred: false), row(2, read: false, starred: true)], accountCount: 1)
        XCTAssertEqual(mixed.markTitle, "Mark read")
        XCTAssertEqual(mixed.markKey, "⇧ I")
        XCTAssertEqual(mixed.starTitle, "Star")
        XCTAssertTrue(mixed.moveEnabled)
        let done: BulkActionsState = BulkActionsState(
            rows: [row(1, read: true, starred: true), row(2, read: true, starred: true)], accountCount: 2)
        XCTAssertEqual(done.markTitle, "Mark unread")
        XCTAssertEqual(done.markKey, "⇧ U")
        XCTAssertEqual(done.starTitle, "Unstar")
        XCTAssertFalse(done.moveEnabled, "two accounts: Move is disabled")
    }

    // MARK: Move picker

    /// A folder mailbox.
    ///
    /// - Parameters:
    ///   - id: The id.
    ///   - name: Its name.
    ///   - kind: Its kind.
    /// - Returns: The mailbox.
    private func mailbox(_ id: Int64, _ name: String, _ kind: MailboxKind = .folder) -> MailboxInfo {
        MailboxInfo(id: id, accountId: 1, name: name, kind: kind, total: 0, unread: 0)
    }

    /// Destinations: Inbox, archive, labels (nested "Parent / Child"), Spam,
    /// Trash; not the current mailbox, Drafts or Sent.
    func testDestinations() {
        let account: AccountInfo = AccountInfo(
            id: 1, email: "w@x", username: "w@x", displayName: "Work", signature: "", canSync: true, auth: .password,
            usesLabels: true, addresses: [])
        let section: AccountSection = AccountSection(
            account: account,
            mailboxes: MailboxOrdering.sorted([
                mailbox(10, "INBOX", .inbox), mailbox(11, "[Gmail]/All Mail", .all), mailbox(12, "Clients"),
                mailbox(13, "Clients/Acme"), mailbox(14, "Invoices"), mailbox(15, "Receipts"), mailbox(16, "[Gmail]/Spam", .junk),
                mailbox(17, "[Gmail]/Trash", .trash), mailbox(18, "[Gmail]/Drafts", .drafts), mailbox(19, "[Gmail]/Sent Mail", .sent),
            ]))
        let all: [MoveDestination] = MovePicker.destinations(in: section, order: LabelOrder(), excluding: [])
        XCTAssertEqual(all.map(\.title), ["Inbox", "All Mail", "Clients", "Clients / Acme", "Invoices", "Receipts", "Spam", "Trash"])
        XCTAssertEqual(all.map(\.icon), [.inbox, .archive, .tag, .tag, .tag, .tag, .spam, .trash])
        XCTAssertEqual(
            MovePicker.destinations(in: section, order: LabelOrder(), excluding: [10]).map(\.title).first, "All Mail",
            "the current mailbox is not offered")
        XCTAssertEqual(
            MovePicker.destinations(in: section, order: LabelOrder(levels: ["": ["Receipts", "Clients"]]), excluding: [])
                .map(\.title),
            ["Inbox", "All Mail", "Receipts", "Clients", "Clients / Acme", "Invoices", "Spam", "Trash"], "the user's own order")
        XCTAssertEqual(MovePicker.filter(all, query: "acm").map(\.title), ["Clients / Acme"])
        XCTAssertEqual(MovePicker.filter(all, query: "").count, 8)
    }
}
