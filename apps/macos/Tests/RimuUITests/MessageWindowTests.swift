import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Message windows: a double-clicked row's conversation in a window of its
/// own, shown as a mail tab shows it, over its own reader; the same
/// conversation reuses its window; actions follow the window with the keyboard.
@MainActor
final class MessageWindowTests: XCTestCase {
    /// The inbox id.
    private let inbox: Int64 = 10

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

    /// A model with the inbox selected.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.selectMailbox(inbox)
        return model
    }

    /// The messages a reader shows, with whether each is expanded.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Pairs of id and expanded state, oldest first.
    private func shown(_ reader: ReaderModel) -> [String] {
        reader.state.messages.map { "\($0.id)\($0.isExpanded ? "+" : "-")" }
    }

    /// A window shows the conversation as a tab does, in its own reader, asks
    /// the view to open it, and leaves the main window's tabs and reader alone.
    func testOpeningAWindowLoadsTheConversationAndRequestsIt() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(4)
        await model.openInWindow(1)

        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        XCTAssertEqual(model.messageWindows.windows.count, 1)
        XCTAssertEqual(shown(window.reader), ["3+", "2+", "1+"])
        XCTAssertEqual(window.title, "Subject 1")
        XCTAssertEqual(service.message(3)?.isRead, true)
        XCTAssertEqual(model.messageWindows.takePendingOpen(), [window.id])
        XCTAssertEqual(model.messageWindows.takePendingOpen(), [], "handed over once")
        XCTAssertTrue(model.tabs.tabs.isEmpty, "no tab is opened")
        XCTAssertFalse(model.tabs.showsTabBar)
        XCTAssertEqual(model.reader.state.row?.id, 4, "the main window keeps its own reader")
        XCTAssertTrue(model.activeReader === model.reader, "the main window still has the keyboard")
    }

    /// Opening a conversation that already has a window asks for that window again.
    func testSameConversationReusesItsWindow() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInWindow(1)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        _ = model.messageWindows.takePendingOpen()

        await model.openInWindow(1)
        XCTAssertEqual(model.messageWindows.windows.count, 1)
        XCTAssertEqual(model.messageWindows.takePendingOpen(), [window.id], "the window is brought forward")

        await model.openInWindow(4)
        XCTAssertEqual(model.messageWindows.windows.count, 2)
    }

    /// A conversation can have a tab and a window at once; each has its own reader.
    func testATabAndAWindowAreIndependent() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInNewTab(1)
        await model.openInWindow(1)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        XCTAssertFalse(tab.reader === window.reader)
        XCTAssertEqual(model.tabs.tabs.count, 1)
    }

    /// While a message window has the keyboard, expanding and the thread
    /// keys act on its reader; when it loses the keyboard they act on the
    /// main window's again.
    func testTheWindowWithTheKeyboardReceivesActions() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(4)
        await model.openInWindow(1)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)

        model.messageWindows.focus(window.id)
        XCTAssertTrue(model.activeReader === window.reader)
        await model.toggleMessage(2)
        XCTAssertEqual(shown(window.reader), ["3+", "2-", "1+"])
        XCTAssertEqual(model.reader.state.row?.id, 4)
        XCTAssertEqual(model.unavailableReason(.next), AppModel.notInMessageWindow, "j and k have no list there")

        model.messageWindows.blur(window.id)
        XCTAssertTrue(model.activeReader === model.reader)
        XCTAssertNil(model.unavailableReason(.next))
    }

    /// Archive in a message window archives its conversation, closes the
    /// window and offers undo; the main window's list loses the row.
    func testArchiveInAWindowClosesIt() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(4)
        await model.openInWindow(1)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        model.messageWindows.focus(window.id)

        await model.perform(.archive)
        XCTAssertTrue(model.messageWindows.windows.isEmpty)
        XCTAssertNil(model.messageWindows.focused)
        XCTAssertNil(model.messageWindows.window(for: window.id))
        XCTAssertNotNil(model.undo.newest)
        XCTAssertFalse(model.list.rows.contains { $0.id == 1 })
        XCTAssertEqual(model.reader.state.row?.id, 4, "the main window's reader is untouched")
    }

    /// Closing the window by hand forgets it and gives the keyboard back.
    func testClosingAWindowForgetsIt() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInWindow(1)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        model.messageWindows.focus(window.id)

        model.messageWindows.windowClosed(window.id)
        XCTAssertTrue(model.messageWindows.windows.isEmpty)
        XCTAssertNil(model.messageWindows.focused)
        XCTAssertEqual(model.messageWindows.takePendingOpen(), [])
    }

    /// Losing the keyboard to another message window does not clear that
    /// window's focus, whichever notification arrives first.
    func testBlurOnlyClearsItsOwnFocus() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInWindow(1)
        await model.openInWindow(4)
        let first: MailTab = model.messageWindows.windows[0]
        let second: MailTab = model.messageWindows.windows[1]

        model.messageWindows.focus(first.id)
        model.messageWindows.focus(second.id)
        model.messageWindows.blur(first.id)
        XCTAssertTrue(model.messageWindows.focused === second)
    }
}
