import AppKit
import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// Mail tabs: opening (one message per tab, same message reuses its tab),
/// switching and closing, the thread strip and panel, n/p bounds, and the
/// keys that drive them.
@MainActor
final class TabsTests: XCTestCase {
    /// The inbox id.
    private let inbox: Int64 = 10

    /// One account; messages 1–5 in the inbox, 1–3 one thread (3 oldest, 1 newest).
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Invoices", kind: .folder)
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

    /// Opening a conversation in a tab shows one message (the first unread),
    /// loads its thread for the strip and panel, marks only that message read,
    /// and leaves the mailbox tab's reader alone.
    func testOpenInNewTabShowsOneMessage() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(4)
        XCTAssertFalse(model.tabs.showsTabBar, "only the mailbox tab: no tab bar")

        await model.openInNewTab(1)

        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(model.tabs.tabs.count, 1)
        XCTAssertTrue(model.tabs.showsTabBar)
        XCTAssertEqual(tab.thread.map(\.id), [3, 2, 1])
        XCTAssertEqual(tab.currentID, 3)
        XCTAssertEqual(tab.reader.state.messages.map(\.id), [3])
        XCTAssertEqual(tab.reader.state.messages.first?.isExpanded, true)
        XCTAssertEqual(tab.title, "Subject 3")
        XCTAssertEqual(service.message(3)?.isRead, true)
        XCTAssertEqual(service.message(2)?.isRead, false)
        XCTAssertEqual(model.reader.state.row?.id, 4, "the mailbox tab keeps its own reader")
        XCTAssertEqual(model.toolbarTitle, "Subject 3")
    }

    /// Opening the same message again focuses its tab instead of adding one.
    func testSameMessageReusesItsTab() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.openInNewTab(1)
        let first: MailTab = try XCTUnwrap(model.tabs.active)
        await model.openInNewTab(4)
        XCTAssertEqual(model.tabs.tabs.count, 2)
        XCTAssertEqual(model.tabs.active?.currentID, 4)

        await model.openInNewTab(1)

        XCTAssertEqual(model.tabs.tabs.count, 2)
        XCTAssertTrue(model.tabs.active === first)
        await model.openInNewTab(3)
        XCTAssertEqual(model.tabs.tabs.count, 2, "the message the tab shows also matches")
    }

    /// Cmd+1 is the mailbox, Cmd+2… the mail tabs in order; numbers past the
    /// last tab do nothing. Closing selects the tab to the left; the mailbox
    /// tab cannot be closed.
    func testSwitchingAndClosing() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.openInNewTab(1)
        await model.openInNewTab(4)
        await model.openInNewTab(5)
        let tabs: [MailTab] = model.tabs.tabs
        XCTAssertEqual(tabs.map(\.currentID), [3, 4, 5])
        XCTAssertEqual(model.tabs.shortcutNumber(of: tabs[1]), 3)

        XCTAssertTrue(model.tabs.select(number: 1))
        XCTAssertNil(model.tabs.active)
        XCTAssertEqual(model.toolbarTitle, "Work · Inbox")
        XCTAssertTrue(model.tabs.select(number: 3))
        XCTAssertTrue(model.tabs.active === tabs[1])
        XCTAssertFalse(model.tabs.select(number: 9))
        XCTAssertTrue(model.tabs.active === tabs[1])

        XCTAssertTrue(model.tabs.closeActive())
        XCTAssertEqual(model.tabs.tabs.map(\.currentID), [3, 5])
        XCTAssertTrue(model.tabs.active === tabs[0], "the tab to the left")
        XCTAssertTrue(model.tabs.closeActive())
        XCTAssertNil(model.tabs.active, "no tab to the left: the mailbox")
        XCTAssertFalse(model.tabs.closeActive(), "Cmd+W on the mailbox closes the window as before")
        model.tabs.close(tabs[2])
        XCTAssertTrue(model.tabs.tabs.isEmpty)
        XCTAssertFalse(model.tabs.showsTabBar)
    }

    /// n and p move through the thread in the same tab and stop at the ends.
    func testThreadNextAndPreviousStopAtTheEnds() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInNewTab(1)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(tab.position, 0)

        await model.perform(.previousInThread)
        XCTAssertEqual(tab.currentID, 3, "already the first")
        await model.perform(.nextInThread)
        XCTAssertEqual(tab.currentID, 2)
        XCTAssertEqual(tab.reader.state.messages.map(\.id), [2])
        XCTAssertEqual(service.message(2)?.isRead, true)
        await model.perform(.nextInThread)
        await model.perform(.nextInThread)
        XCTAssertEqual(tab.currentID, 1, "stops at the newest")
        XCTAssertEqual(model.tabs.tabs.count, 1, "the same tab")
        await model.perform(.previousInThread)
        XCTAssertEqual(tab.currentID, 2)
    }

    /// ";" opens and closes the thread panel of the active mail tab; a row in
    /// the panel shows that message in the same tab.
    func testThreadPanel() async throws {
        let model: AppModel = await makeModel(makeService())
        XCTAssertNotNil(model.unavailableReason(.toggleThreadPanel), "the mailbox tab has no thread panel")
        await model.openInNewTab(1)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertFalse(tab.isThreadPanelOpen)

        await model.perform(.toggleThreadPanel)
        XCTAssertTrue(tab.isThreadPanelOpen)
        await model.showInTab(1)
        XCTAssertEqual(tab.currentID, 1)
        XCTAssertEqual(tab.title, "Subject 1")
        await model.perform(.toggleThreadPanel)
        XCTAssertFalse(tab.isThreadPanelOpen)
    }

    /// A single-message tab has no thread to show.
    func testSingleMessageTab() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.openInNewTab(4)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(tab.thread.map(\.id), [4])
        XCTAssertFalse(tab.hasThread)
        XCTAssertNotNil(model.unavailableReason(.toggleThreadPanel))
        XCTAssertNotNil(model.unavailableReason(.nextInThread))
    }

    /// Shift+O opens the selected row in a new tab; choosing a mailbox in the
    /// sidebar goes back to the mailbox tab.
    func testOpenSelectedAndBackToTheMailbox() async throws {
        let model: AppModel = await makeModel(makeService())
        XCTAssertNotNil(model.unavailableReason(.openInNewTab), "nothing selected")
        await model.open(5)
        await model.perform(.openInNewTab)
        XCTAssertEqual(model.tabs.active?.currentID, 5)

        await model.select(.mailbox(id: 11))

        XCTAssertNil(model.tabs.active)
        XCTAssertEqual(model.tabs.tabs.count, 1, "the mail tab stays open")
        XCTAssertEqual(model.toolbarTitle, "Work · Invoices")
    }

    /// Thread strip text.
    func testThreadStripText() {
        XCTAssertEqual(ThreadStrip.positionText(index: 4, count: 5), "Message 5 of 5 in a thread")
        XCTAssertEqual(ThreadPanel.headerText(count: 5), "Thread · 5 messages")
    }

    /// The keys: Shift+O, ";" and n/p as single keys; Cmd+1…9 and Cmd+W as tab keys.
    func testTabKeys() {
        XCTAssertEqual(KeyboardMap.command(characters: "O", hasCommandLikeModifier: false), .openInNewTab)
        XCTAssertEqual(KeyboardMap.command(characters: ";", hasCommandLikeModifier: false), .toggleThreadPanel)
        XCTAssertNil(KeyCommandMonitor.command(characters: ";", modifiers: [], isTyping: true), "typing a ; stays typing")
        XCTAssertEqual(KeyCommandMonitor.tabKey(characters: "1", modifiers: [.command]), .select(1))
        XCTAssertEqual(KeyCommandMonitor.tabKey(characters: "9", modifiers: [.command]), .select(9))
        XCTAssertEqual(KeyCommandMonitor.tabKey(characters: "w", modifiers: [.command]), .close)
        XCTAssertNil(KeyCommandMonitor.tabKey(characters: "0", modifiers: [.command]))
        XCTAssertNil(KeyCommandMonitor.tabKey(characters: "2", modifiers: []))
        XCTAssertNil(KeyCommandMonitor.tabKey(characters: "w", modifiers: [.command, .shift]))
    }

    /// Archive in a mail tab archives its conversation and closes the tab.
    func testArchiveInATabClosesIt() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInNewTab(1)

        await model.perform(.archive)

        XCTAssertTrue(model.tabs.tabs.isEmpty)
        XCTAssertFalse(service.ids(in: inbox).contains(1))
        XCTAssertFalse(model.list.rows.contains { $0.id == 1 })
        XCTAssertNotNil(model.undo.offer)
    }
}
