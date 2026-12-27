import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The message list's right-click menu (Figma "19 · Message list menu"):
/// its items for one conversation, a selection and an Outbox row, where it
/// opens, its keys, and what each item does to the row that was clicked.
@MainActor
final class RowMenuTests: XCTestCase {
    /// Two accounts: Work (IMAP; inbox 10 with conversations 1…5, archive 11,
    /// folder 12 "Clients", Trash 15) and Personal (Gmail; inbox 20 with
    /// conversations 6, 7, label 21 "Receipts").
    ///
    /// - Returns: The fake and the model, showing Work's inbox with conversation 1 open.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addAccount(id: 2, email: "p@gmail.example", displayName: "Personal", usesLabels: true)
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 15, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Receipts", kind: .folder)
        service.addMessages([1, 2, 3, 4, 5], to: 10)
        service.addMessages([6, 7], to: 20)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return (service, model)
    }

    /// The items of an entry list, with `nil` for a separator.
    ///
    /// - Parameter entries: The menu's entries.
    /// - Returns: The items in order.
    private func items(_ entries: [RowMenuEntry]) -> [RowMenuItem?] {
        entries.map { entry in
            switch entry {
            case .item(let item, _):
                return item
            case .separator, .reason:
                return nil
            }
        }
    }

    /// The disabled items of an entry list.
    ///
    /// - Parameter entries: The menu's entries.
    /// - Returns: The items that cannot be chosen.
    private func disabled(_ entries: [RowMenuEntry]) -> [RowMenuItem] {
        entries.compactMap { entry in
            switch entry {
            case .item(let item, let enabled):
                return enabled ? nil : item
            case .separator, .reason:
                return nil
            }
        }
    }

    // MARK: Items

    /// One conversation: five groups, the last Print…, Save Message…, Show Headers and Show Raw Message (the sender line, when there is one, comes after it:
    /// `SpamTests`); the read and star items follow the row; Label… only for Gmail.
    func testConversationItems() {
        XCTAssertEqual(
            items(RowMenu.conversation(isRead: false, isStarred: false, usesLabels: true)),
            [
                .reply, .replyAll, .forward, nil, .openInNewTab, .openInWindow, nil, .markRead, .star, nil, .archive, .trash,
                .spam, .snooze, .move, .label, nil, .print, .saveMessage, .showHeaders, .showRawMessage,
            ])
        XCTAssertEqual(
            items(RowMenu.conversation(isRead: true, isStarred: true, usesLabels: false)),
            [
                .reply, .replyAll, .forward, nil, .openInNewTab, .openInWindow, nil, .markUnread, .unstar, nil, .archive, .trash,
                .spam, .snooze, .move, nil, .print, .saveMessage, .showHeaders, .showRawMessage,
            ])
        XCTAssertEqual(disabled(RowMenu.conversation(isRead: true, isStarred: true, usesLabels: true)), [])
    }

    /// Several selected: no reply or open group; Move… and Label… are disabled across accounts.
    func testSelectionItems() {
        let unread: MessageRow = FakeMailService.row(id: 1, read: false)
        let read: MessageRow = FakeMailService.row(id: 2, read: true)
        let one: BulkActionsState = BulkActionsState(rows: [unread, read], accountCount: 1)
        XCTAssertEqual(
            items(RowMenu.selection(one, showsLabel: true)),
            [.markRead, .star, nil, .archive, .trash, .spam, .snooze, .move, .label])
        XCTAssertEqual(disabled(RowMenu.selection(one, showsLabel: true)), [])
        XCTAssertEqual(
            items(RowMenu.selection(one, showsLabel: false)), [.markRead, .star, nil, .archive, .trash, .spam, .snooze, .move])
        let allRead: BulkActionsState = BulkActionsState(rows: [read], accountCount: 1)
        XCTAssertEqual(items(RowMenu.selection(allRead, showsLabel: false)).first, .markUnread)
        let across: BulkActionsState = BulkActionsState(rows: [unread, read], accountCount: 2)
        XCTAssertEqual(disabled(RowMenu.selection(across, showsLabel: true)), [.move, .label])
    }

    /// Titles and keycaps as drawn.
    func testTitlesAndKeys() {
        let expected: [RowMenuItem: (String, String?)] = [
            .reply: ("Reply", "R"), .replyAll: ("Reply All", "A"), .forward: ("Forward", "F"),
            .openInNewTab: ("Open in New Tab", "⇧ O"), .openInWindow: ("Open in New Window", nil),
            .markRead: ("Mark as Read", "⇧ I"), .markUnread: ("Mark as Unread", "⇧ U"), .star: ("Star", "S"),
            .unstar: ("Unstar", "S"), .archive: ("Archive", "E"), .trash: ("Move to Trash", "#"), .move: ("Move…", "V"),
            .snooze: ("Snooze", "B"), .unsnooze: ("Unsnooze", "B"),
            .spam: ("Move to Spam", "!"), .notSpam: ("Not Spam", "!"), .blockSender: ("Block Sender", nil),
            .unblockSender: ("Unblock Sender", nil),
            .label: ("Label…", "L"), .cancelSend: ("Cancel send", nil), .print: ("Print…", "⌘P"),
            .saveMessage: ("Save Message…", "⇧⌘S"), .showHeaders: ("Show Headers", "⇧⌘H"),
            .showRawMessage: ("Show Raw Message", "⌥⌘U"),
            .renameSavedSearch: ("Rename", nil), .removeSavedSearch: ("Remove", nil),
            .newLabelInside: ("New Label Inside…", nil), .newFolderInside: ("New Folder Inside…", nil),
            .newLabel: ("New Label…", nil), .newFolder: ("New Folder…", nil), .renameFolder: ("Rename", nil),
            .moveFolder: ("Move…", nil),
            .deleteFolder: ("Delete…", nil), .sortLabels: ("Sort A to Z", nil), .tryAgain: ("Try Again", nil),
            .signInAgain: ("Sign In Again…", nil),
            .markAllRead: ("Mark All as Read", nil),
            .emptyTrash: ("Empty Trash…", nil), .deleteForGood: ("Delete for Good…", "#"),
        ]
        for item in RowMenuItem.allCases {
            XCTAssertEqual(item.title, expected[item]?.0, "\(item)")
            XCTAssertEqual(item.key, expected[item]?.1, "\(item)")
        }
    }

    // MARK: Layout and keys

    /// 228 wide; 28 a row, 9 a separator, 5 around; it opens at the click and stays inside the window.
    func testSizeAndPlacement() {
        let entries: [RowMenuEntry] = RowMenu.conversation(isRead: false, isStarred: false, usesLabels: true)
        let size: CGSize = RowMenu.size(of: entries)
        XCTAssertEqual(size, CGSize(width: 228, height: 17 * 28 + 4 * 9 + 10))
        let window: CGSize = CGSize(width: 1440, height: 900)
        XCTAssertEqual(RowMenu.origin(click: CGPoint(x: 400, y: 200), size: size, in: window), CGPoint(x: 400, y: 200))
        XCTAssertEqual(
            RowMenu.origin(click: CGPoint(x: 1400, y: 200), size: size, in: window).x, 1400 - 228, "near the right edge it opens leftwards")
        XCTAssertEqual(
            RowMenu.origin(click: CGPoint(x: 400, y: 800), size: size, in: window).y, 800 - size.height, "near the bottom it opens upwards")
        XCTAssertEqual(
            RowMenu.origin(click: CGPoint(x: 400, y: 200), size: size, in: CGSize(width: 600, height: 300)).y, 8,
            "in a window too short for it either way it keeps to the top margin")
    }

    /// Up and Down skip separators and disabled items and stop at the ends.
    func testHighlightMoves() {
        let entries: [RowMenuEntry] = [
            .item(.markRead, enabled: true), .separator, .item(.archive, enabled: true), .item(.move, enabled: false),
            .item(.label, enabled: false),
        ]
        XCTAssertEqual(RowMenu.highlight(after: nil, by: 1, in: entries), 0)
        XCTAssertEqual(RowMenu.highlight(after: nil, by: -1, in: entries), 2, "Up from nothing: the last item that can be chosen")
        XCTAssertEqual(RowMenu.highlight(after: 0, by: 1, in: entries), 2)
        XCTAssertEqual(RowMenu.highlight(after: 2, by: 1, in: entries), 2)
        XCTAssertEqual(RowMenu.highlight(after: 2, by: -1, in: entries), 0)
        XCTAssertEqual(RowMenu.highlight(after: 0, by: -1, in: entries), 0)
    }

    // MARK: Opening

    /// A right-click on a row that is not open: the menu is for that row
    /// alone; the row is not opened or marked read and the cursor stays.
    func testOpensForTheClickedRowWithoutOpeningIt() async throws {
        let (_, model) = await makeApp()
        model.openRowMenu(.conversation(3), at: CGPoint(x: 300, y: 240))
        let menu: RowMenuState = try XCTUnwrap(model.rowMenu)
        XCTAssertEqual(menu.target, .conversation(3))
        XCTAssertEqual(menu.point, CGPoint(x: 300, y: 240))
        XCTAssertNil(menu.highlighted)
        XCTAssertEqual(model.rowMenuRing, .conversation(3))
        XCTAssertEqual(model.list.selectedID, 1)
        XCTAssertEqual(model.list.rows.first { $0.id == 3 }?.isRead, false)
        XCTAssertFalse(items(menu.entries).contains(.label), "an IMAP account has no Label…")
        XCTAssertTrue(model.suspendsWindowShortcuts, "single keys go to nothing while it is open")
        model.closeRowMenu()
        XCTAssertNil(model.rowMenu)
        XCTAssertNil(model.rowMenuRing)
    }

    /// A Gmail account's row has Label….
    func testGmailRowHasLabel() async throws {
        let (_, model) = await makeApp()
        await model.selectMailbox(20)
        model.openRowMenu(.conversation(6), at: .zero)
        XCTAssertEqual(items(try XCTUnwrap(model.rowMenu).entries).suffix(8), [.label, nil, .print, .saveMessage, .showHeaders, .showRawMessage, nil, .blockSender])
    }

    /// Inside a selection the menu is for the selection; outside it, for the
    /// clicked row alone, and the selection stays.
    func testSelectionAndOutsideIt() async throws {
        let (_, model) = await makeApp()
        await model.selectRange(to: 3)
        model.openRowMenu(.conversation(2), at: .zero)
        XCTAssertEqual(try XCTUnwrap(model.rowMenu).target, .selection([1, 2, 3]))
        XCTAssertNil(model.rowMenuRing, "the selection is already marked")
        XCTAssertEqual(items(try XCTUnwrap(model.rowMenu).entries).first, .markRead)
        model.openRowMenu(.conversation(5), at: .zero)
        XCTAssertEqual(try XCTUnwrap(model.rowMenu).target, .conversation(5))
        XCTAssertEqual(model.list.selectedRows.map(\.id), [1, 2, 3])
    }

    /// No menu for a row that is gone, or while another overlay is open.
    func testDoesNotOpen() async {
        let (_, model) = await makeApp()
        model.openRowMenu(.conversation(99), at: .zero)
        XCTAssertNil(model.rowMenu)
        model.openPalette()
        model.openRowMenu(.conversation(2), at: .zero)
        XCTAssertNil(model.rowMenu)
    }

    // MARK: Choosing

    /// Archive on a row that is not open: it leaves, with the single wording
    /// and an undo; the open conversation and the cursor stay.
    func testArchiveAnotherRowKeepsTheCursor() async {
        let (service, model) = await makeApp()
        model.openRowMenu(.conversation(3), at: .zero)
        await model.chooseRowMenu(.archive)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 4, 5])
        XCTAssertEqual(model.undo.offer?.label, "Archived")
        XCTAssertEqual(model.list.selectedID, 1)
        XCTAssertEqual(model.reader.state.row?.id, 1)
        await model.perform(.undo)
        XCTAssertEqual(Set(service.ids(in: 10)), [1, 2, 3, 4, 5])
    }

    /// Outside a selection the item acts on its row and the selection stays, less that row.
    func testTrashOutsideTheSelectionKeepsIt() async {
        let (service, model) = await makeApp()
        await model.selectRange(to: 2)
        model.openRowMenu(.conversation(4), at: .zero)
        await model.chooseRowMenu(.trash)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 5])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Trash")
        XCTAssertEqual(model.list.selectedRows.map(\.id), [1, 2])
    }

    /// Mark as Read and Star on a row that is not open change that row only.
    func testFlagsOnAnotherRow() async throws {
        let (_, model) = await makeApp()
        model.openRowMenu(.conversation(4), at: .zero)
        await model.chooseRowMenu(.markRead)
        XCTAssertEqual(model.list.rows.first { $0.id == 4 }?.isRead, true)
        XCTAssertEqual(model.undo.offer?.label, "Marked read")
        XCTAssertEqual(model.list.selectedID, 1)
        model.openRowMenu(.conversation(4), at: .zero)
        XCTAssertTrue(items(try XCTUnwrap(model.rowMenu).entries).contains(.markUnread))
        await model.chooseRowMenu(.star)
        XCTAssertEqual(model.list.rows.first { $0.id == 4 }?.isStarred, true)
        XCTAssertEqual(model.list.rows.first { $0.id == 1 }?.isStarred, false)
    }

    /// On the open row the items are the keys' own commands.
    func testOpenRowUsesTheCommand() async {
        let (service, model) = await makeApp()
        model.openRowMenu(.conversation(1), at: .zero)
        await model.chooseRowMenu(.archive)
        XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5])
        XCTAssertEqual(model.undo.offer?.label, "Archived")
        XCTAssertEqual(model.list.selectedID, 2, "as `e` does, the next conversation opens")
    }

    /// Over a selection the items are the bulk actions.
    func testSelectionArchive() async {
        let (service, model) = await makeApp()
        await model.selectRange(to: 3)
        model.openRowMenu(.conversation(2), at: .zero)
        await model.chooseRowMenu(.archive)
        XCTAssertEqual(service.ids(in: 10), [4, 5])
        XCTAssertEqual(model.undo.offer?.label, "Archived 3 conversations")
    }

    /// Move… opens the picker for the clicked row.
    func testMoveOpensThePicker() async throws {
        let (_, model) = await makeApp()
        model.openRowMenu(.conversation(3), at: .zero)
        await model.chooseRowMenu(.move)
        XCTAssertNil(model.rowMenu)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.rows.map(\.id), [3])
    }

    /// Label… opens the Label picker for a Gmail row.
    func testLabelOpensThePicker() async throws {
        let (_, model) = await makeApp()
        await model.selectMailbox(20)
        await model.open(6)
        model.openRowMenu(.conversation(7), at: .zero)
        await model.chooseRowMenu(.label)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.purpose, .label)
        XCTAssertEqual(picker.rows.map(\.id), [7])
    }

    /// Open in New Tab and Open in New Window open the clicked row's conversation.
    func testOpenInTabAndWindow() async {
        let (_, model) = await makeApp()
        model.openRowMenu(.conversation(3), at: .zero)
        await model.chooseRowMenu(.openInNewTab)
        XCTAssertEqual(model.tabs.active?.rowID, 3)
        model.tabs.selectMailbox()
        model.openRowMenu(.conversation(4), at: .zero)
        await model.chooseRowMenu(.openInWindow)
        XCTAssertEqual(model.messageWindows.windows.map(\.rowID), [4])
    }

    /// Reply on a row that is not open starts a reply to it in a compose window.
    func testReplyToAnotherRow() async {
        let (service, model) = await makeApp()
        model.openRowMenu(.conversation(3), at: .zero)
        await model.chooseRowMenu(.reply)
        XCTAssertTrue(service.calls.contains("replyDraft"))
        XCTAssertEqual(model.compose.models.values.first?.draft.markdown.contains("quoted 3"), true)
        XCTAssertEqual(model.list.selectedID, 1)
    }

    /// Up, Down and Return in the open menu.
    func testKeys() async {
        let (service, model) = await makeApp()
        model.openRowMenu(.conversation(3), at: .zero)
        model.moveRowMenuHighlight(by: -1)
        XCTAssertEqual(model.rowMenu?.highlighted, (model.rowMenu?.entries.count ?? 0) - 1)
        let archive: Int? = model.rowMenu?.entries.firstIndex(of: .item(.archive, enabled: true))
        var steps: Int = 0
        while model.rowMenu?.highlighted != archive, steps < 20 {
            model.moveRowMenuHighlight(by: -1)
            steps += 1
        }
        await model.runHighlightedRowMenuItem()
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 4, 5], "Up reaches Archive, and Return runs it")
    }

    // MARK: Outbox

    /// An Outbox row that is not going out yet has one item, Cancel send,
    /// which moves it to Drafts as the pane's Cancel does.
    func testOutboxCancelSend() async throws {
        let (service, model) = await makeApp()
        service.addOutboxEntry(id: 31, accountID: 1, subject: "Hello", to: [Person(name: "Ann", email: "a@x.example")])
        await model.outbox.refresh()
        await model.select(.outbox)
        model.openRowMenu(.outgoing(31), at: .zero)
        let menu: RowMenuState = try XCTUnwrap(model.rowMenu)
        XCTAssertEqual(menu.target, .outgoing(31))
        XCTAssertEqual(menu.entries, [.item(.cancelSend, enabled: true)])
        XCTAssertEqual(model.rowMenuRing, .outgoing(31))
        await model.chooseRowMenu(.cancelSend)
        XCTAssertTrue(model.outbox.entries.isEmpty)
        XCTAssertEqual(model.undo.offer?.label, "Moved to Drafts")
    }

    /// A message that is going out now has no menu.
    func testNoMenuWhileSending() {
        XCTAssertTrue(RowMenu.outgoingHasMenu(.queued))
        XCTAssertTrue(RowMenu.outgoingHasMenu(.waiting(attempts: 1)))
        XCTAssertTrue(RowMenu.outgoingHasMenu(.failed(short: "", plain: "", attempts: 3)))
        XCTAssertFalse(RowMenu.outgoingHasMenu(.sending))
    }
}
