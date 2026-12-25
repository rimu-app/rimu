import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The threaded message list (Figma 100:9774): conversation rows expand to
/// one child row per message; selection and movement run through the
/// visible rows.
@MainActor
final class ThreadedListTests: XCTestCase {
    /// The inbox id.
    private let inbox: Int64 = 10

    // MARK: The pure visible-rows model

    /// A row standing for a conversation.
    ///
    /// - Parameters:
    ///   - id: Row (newest message) id.
    ///   - thread: Thread id.
    ///   - count: Messages in the conversation.
    /// - Returns: The row.
    private func row(_ id: UInt64, thread: Int64, count: UInt32) -> MessageRow {
        var row: MessageRow = FakeMailService.row(id: id, read: true)
        row.threadId = thread
        row.threadCount = count
        return row
    }

    /// Rows 1 (thread 100, three messages), 4 and 5 (single).
    private var rows: [MessageRow] {
        [row(1, thread: 100, count: 3), row(4, thread: 4, count: 1), row(5, thread: 5, count: 1)]
    }

    /// Thread 100's messages, oldest first.
    private var children: [Int64: [MessageRow]] {
        [100: [row(3, thread: 100, count: 3), row(2, thread: 100, count: 3), row(1, thread: 100, count: 3)]]
    }

    /// Collapsed rows list only conversations; expanded ones add their
    /// messages oldest first right under them; single-message rows and
    /// search results have no children.
    func testVisibleRows() {
        let collapsed: ThreadedListRows = ThreadedListRows(rows: rows, conversations: true, expanded: [], children: children)
        XCTAssertEqual(collapsed.items, [.conversation(1), .conversation(4), .conversation(5)])

        let expanded: ThreadedListRows = ThreadedListRows(rows: rows, conversations: true, expanded: [100], children: children)
        XCTAssertEqual(
            expanded.items,
            [
                .conversation(1), .child(row: 1, message: 3), .child(row: 1, message: 2), .child(row: 1, message: 1),
                .conversation(4), .conversation(5),
            ])

        XCTAssertEqual(
            ThreadedListRows(rows: rows, conversations: true, expanded: [100], children: [:]).items,
            [.conversation(1), .conversation(4), .conversation(5)], "nothing to show until the messages are loaded")
        XCTAssertTrue(ThreadedListRows.hasChildren(rows[0], conversations: true))
        XCTAssertFalse(ThreadedListRows.hasChildren(rows[1], conversations: true), "a single message has no chevron")
        XCTAssertFalse(ThreadedListRows.hasChildren(rows[0], conversations: false), "search results stay single rows")
        XCTAssertEqual(
            ThreadedListRows(rows: rows, conversations: false, expanded: [100], children: children).items,
            [.conversation(1), .conversation(4), .conversation(5)])
    }

    /// Movement runs through children and stops at the ends; no selection starts at the top.
    func testMovement() {
        let list: ThreadedListRows = ThreadedListRows(rows: rows, conversations: true, expanded: [100], children: children)
        XCTAssertEqual(list.neighbour(of: nil, by: 1), .conversation(1))
        XCTAssertEqual(list.neighbour(of: .conversation(1), by: 1), .child(row: 1, message: 3))
        XCTAssertEqual(list.neighbour(of: .child(row: 1, message: 1), by: 1), .conversation(4))
        XCTAssertEqual(list.neighbour(of: .conversation(4), by: -1), .child(row: 1, message: 1))
        XCTAssertEqual(list.neighbour(of: .conversation(1), by: -1), .conversation(1))
        XCTAssertEqual(list.neighbour(of: .conversation(5), by: 1), .conversation(5))
        XCTAssertEqual(list.neighbour(of: .child(row: 1, message: 9), by: 1), .conversation(1), "unknown: the top")
        XCTAssertNil(ThreadedListRows(rows: [], conversations: true, expanded: [], children: [:]).neighbour(of: nil, by: 1))
    }

    // MARK: The list and the reader

    /// One account; messages 1–5 in the inbox, 1–3 one thread (3 oldest, 1 newest).
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: inbox)
        service.setThread([1, 2, 3], threadId: 100)
        return service
    }

    /// A model with the inbox shown.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        await model.selectMailbox(inbox)
        return model
    }

    /// The chevron expands and collapses without selecting; children are the
    /// conversation's messages, loaded off the main thread.
    func testExpandAndCollapseInPlace() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)

        await model.toggleThread(1)

        XCTAssertEqual(model.list.visible.items.count, 6)
        XCTAssertEqual(model.list.children(of: 1).map(\.id), [3, 2, 1])
        XCTAssertNil(model.list.selection, "expanding selects nothing")
        XCTAssertTrue(model.list.isExpanded(1))
        XCTAssertEqual(service.mainThreadCalls, 0)

        await model.toggleThread(1)
        XCTAssertFalse(model.list.isExpanded(1))
        XCTAssertEqual(model.list.visible.items.count, 3)
        await model.toggleThread(4)
        XCTAssertFalse(model.list.isExpanded(4), "a single message does not expand")
    }

    /// Selecting a child opens the conversation with that message expanded;
    /// the conversation row is then not drawn selected. j and k run through
    /// the children.
    func testSelectingAChildAndMoving() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.handleThreadKey(.expand)

        await model.perform(.next)

        XCTAssertEqual(model.list.selection, .child(row: 1, message: 3))
        XCTAssertEqual(model.list.selectedID, 1, "actions act on the conversation row")
        XCTAssertEqual(model.reader.state.row?.id, 1)
        XCTAssertEqual(model.reader.state.messages.filter(\.isExpanded).map(\.id), [3])

        await model.openChild(row: 1, message: 2)
        XCTAssertEqual(model.reader.state.messages.filter(\.isExpanded).map(\.id), [2])
        XCTAssertEqual(service.message(2)?.isRead, true)
        XCTAssertEqual(model.list.children(of: 1).first { $0.id == 2 }?.isRead, true, "the child row reads as read")

        await model.perform(.next)
        await model.perform(.next)
        XCTAssertEqual(model.list.selection, .conversation(4))
        XCTAssertEqual(model.reader.state.row?.id, 4)
        await model.perform(.previous)
        XCTAssertEqual(model.list.selection, .child(row: 1, message: 1))
    }

    /// Right expands the selected conversation; Left collapses it, and from a
    /// child collapses and selects the conversation row.
    func testRightAndLeft() async {
        let model: AppModel = await makeModel(makeService())
        await model.handleThreadKey(.collapse)
        XCTAssertNil(model.list.selection, "nothing selected: nothing happens")
        await model.open(4)
        await model.handleThreadKey(.expand)
        XCTAssertFalse(model.list.isExpanded(4))

        await model.open(1)
        await model.handleThreadKey(.expand)
        XCTAssertTrue(model.list.isExpanded(1))
        await model.openChild(row: 1, message: 2)

        await model.handleThreadKey(.collapse)

        XCTAssertFalse(model.list.isExpanded(1))
        XCTAssertEqual(model.list.selection, .conversation(1))
        XCTAssertEqual(model.reader.state.row?.id, 1)

        await model.handleThreadKey(.expand)
        await model.handleThreadKey(.collapse)
        XCTAssertFalse(model.list.isExpanded(1))
        XCTAssertEqual(model.list.selection, .conversation(1))
    }

    /// A live reload keeps expanded conversations and their selected child,
    /// with fresh children.
    func testReloadKeepsExpansion() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.toggleThread(1)
        await model.openChild(row: 1, message: 3)
        service.addMessages([6], to: inbox)
        service.setThread([1, 2, 3, 6], threadId: 100)

        await model.refreshLive()

        XCTAssertTrue(model.list.isExpanded(1))
        XCTAssertEqual(model.list.children(of: 1).count, 4)
        XCTAssertEqual(model.list.selection, .child(row: 1, message: 3))
    }

    /// Up and Down reach the list from anywhere in the main window, like `j`
    /// and `k`: with Shift they extend the selection; not while a text view
    /// or a control has the keyboard, and not with Command, Control or Option.
    func testUpAndDownReachTheListWithoutListFocus() {
        let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
        XCTAssertEqual(KeyCommandMonitor.listArrowCommand(characters: "\u{F701}", modifiers: arrow, ownsArrows: false), .next)
        XCTAssertEqual(KeyCommandMonitor.listArrowCommand(characters: "\u{F700}", modifiers: arrow, ownsArrows: false), .previous)
        XCTAssertEqual(
            KeyCommandMonitor.listArrowCommand(characters: "\u{F701}", modifiers: arrow.union(.shift), ownsArrows: false),
            .extendSelectionDown)
        XCTAssertEqual(
            KeyCommandMonitor.listArrowCommand(characters: "\u{F700}", modifiers: arrow.union(.shift), ownsArrows: false),
            .extendSelectionUp)
        XCTAssertNil(KeyCommandMonitor.listArrowCommand(characters: "\u{F701}", modifiers: arrow, ownsArrows: true))
        XCTAssertNil(KeyCommandMonitor.listArrowCommand(characters: "\u{F701}", modifiers: arrow.union(.command), ownsArrows: false))
        XCTAssertNil(KeyCommandMonitor.listArrowCommand(characters: "\u{F700}", modifiers: arrow.union(.option), ownsArrows: false))
        XCTAssertNil(KeyCommandMonitor.listArrowCommand(characters: "\u{F703}", modifiers: arrow, ownsArrows: false))
        XCTAssertNil(KeyCommandMonitor.listArrowCommand(characters: "j", modifiers: [], ownsArrows: false))
    }

    /// Right and Left reach the list from anywhere in the main window, but not
    /// while typing or with modifiers; in a mail tab they are left alone.
    func testArrowKeysMapping() async {
        XCTAssertEqual(KeyCommandMonitor.threadKey(characters: "\u{F703}", modifiers: [.function, .numericPad], isTyping: false), .expand)
        XCTAssertEqual(KeyCommandMonitor.threadKey(characters: "\u{F702}", modifiers: [.function, .numericPad], isTyping: false), .collapse)
        XCTAssertNil(KeyCommandMonitor.threadKey(characters: "\u{F703}", modifiers: [.function], isTyping: true))
        XCTAssertNil(KeyCommandMonitor.threadKey(characters: "\u{F703}", modifiers: [.function, .command], isTyping: false))
        XCTAssertNil(KeyCommandMonitor.threadKey(characters: "\u{F701}", modifiers: [.function], isTyping: false))

        let model: AppModel = await makeModel(makeService())
        await model.open(1)
        let handled: Bool = await model.handleThreadKey(.expand)
        XCTAssertTrue(handled)
        XCTAssertTrue(model.list.isExpanded(1))
        await model.openInNewTab(4)
        let inTab: Bool = await model.handleThreadKey(.collapse)
        XCTAssertFalse(inTab, "a mail tab has no list")
        XCTAssertTrue(model.list.isExpanded(1))
    }

    /// Search results keep single rows.
    func testSearchHasNoChildren() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("x", [1])
        let model: AppModel = await makeModel(service)
        model.updateSearch("x")
        await model.searchTask?.value
        await model.open(1)
        await model.handleThreadKey(.expand)
        XCTAssertEqual(model.list.visible.items, [.conversation(1)])
    }
}
