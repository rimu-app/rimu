import AppKit
import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// Mail tabs: a tab shows a conversation exactly as the mailbox tab does,
/// in its own reader; the same conversation reuses its tab; switching,
/// closing, actions and the keys that drive them.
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

    /// The messages a reader shows on screen, with whether each is expanded.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Id and "+" (expanded) or "-" (collapsed), oldest first.
    private func shown(_ reader: ReaderModel) -> [String] {
        reader.visibleMessages.map { "\($0.id)\($0.isExpanded ? "+" : "-")" }
    }

    /// A tab opens on the one message the mailbox tab would expand (the first
    /// unread), with the others hidden behind "Older messages" and only that
    /// one marked read; Show thread then shows the conversation exactly as the
    /// mailbox tab's reading pane does. The tab has its own reader.
    func testTabShowsTheSameThreadViewAsTheMailboxTab() async throws {
        let mailboxService: FakeMailService = makeService()
        let mailbox: AppModel = await makeModel(mailboxService)
        await mailbox.open(1)

        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(4)
        XCTAssertFalse(model.tabs.showsTabBar, "only the mailbox tab: no tab bar")
        await model.openInNewTab(1)

        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(model.tabs.tabs.count, 1)
        XCTAssertTrue(model.tabs.showsTabBar)
        XCTAssertEqual(shown(tab.reader), ["3+"])
        XCTAssertEqual(tab.reader.hiddenMessages.map(\.id), [2, 1])
        XCTAssertTrue(tab.reader.isSingleMessage)
        XCTAssertNotNil(model.unavailableReason(.nextInThread), "one message on screen")
        await model.perform(.nextInThread)
        XCTAssertEqual(shown(tab.reader), ["3+"], "n does nothing before the thread is shown")
        XCTAssertEqual(tab.reader.state.row?.id, 1)
        XCTAssertEqual(tab.title, "Subject 1")
        XCTAssertEqual(service.message(3)?.isRead, true)
        XCTAssertEqual(service.message(2)?.isRead, false)
        XCTAssertEqual(model.reader.state.row?.id, 4, "the mailbox tab keeps its own reader")
        XCTAssertEqual(model.toolbarTitle, "Subject 1")
        XCTAssertTrue(model.activeReader === tab.reader)

        tab.reader.showThread()

        XCTAssertFalse(tab.reader.isSingleMessage)
        XCTAssertTrue(tab.reader.hiddenMessages.isEmpty)
        XCTAssertEqual(shown(tab.reader), shown(mailbox.reader))
        XCTAssertEqual(shown(tab.reader), ["3+", "2-", "1-"])
        XCTAssertEqual(service.message(2)?.isRead, false, "showing the thread marks nothing")
    }

    /// With the thread shown, expanding, collapsing and n/p act on the shown
    /// tab's reader, as in the mailbox tab.
    func testExpandCollapseAndStepInATab() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.openInNewTab(1)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        tab.reader.showThread()

        await model.expandMessage(1)
        XCTAssertEqual(shown(tab.reader), ["3+", "2-", "1+"])
        XCTAssertEqual(service.message(1)?.isRead, true)
        await model.toggleMessage(3)
        XCTAssertEqual(shown(tab.reader), ["3-", "2-", "1+"])
        await model.perform(.previousInThread)
        XCTAssertEqual(shown(tab.reader), ["3-", "2+", "1+"])
        XCTAssertEqual(service.message(2)?.isRead, true)
        XCTAssertEqual(model.reader.state, .empty, "the mailbox tab's reader is untouched")
    }

    /// Opening any row of a conversation that has a tab shows that tab.
    func testSameConversationReusesItsTab() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("subject", [2])
        let model: AppModel = await makeModel(service)
        await model.openInNewTab(1)
        let first: MailTab = try XCTUnwrap(model.tabs.active)
        await model.openInNewTab(4)
        XCTAssertEqual(model.tabs.tabs.count, 2)
        XCTAssertEqual(model.tabs.active?.reader.state.row?.id, 4)

        await model.openInNewTab(1)
        XCTAssertEqual(model.tabs.tabs.count, 2)
        XCTAssertTrue(model.tabs.active === first)

        model.updateSearch("subject")
        await model.searchTask?.value
        await model.openInNewTab(2)
        XCTAssertEqual(model.tabs.tabs.count, 2, "a search hit of the same conversation")
        XCTAssertTrue(model.tabs.active === first)
    }

    /// A search hit opens on the hit alone; Show thread shows its conversation
    /// with the hit expanded.
    func testSearchHitOpensItsConversation() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("subject", [2])
        let model: AppModel = await makeModel(service)
        model.updateSearch("subject")
        await model.searchTask?.value

        await model.openInNewTab(2)

        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(shown(tab.reader), ["2+"])
        XCTAssertEqual(tab.reader.hiddenMessages.map(\.id), [3, 1])
        XCTAssertEqual(tab.reader.state.row?.id, 2)
        XCTAssertEqual(service.message(2)?.isRead, true)
        XCTAssertEqual(service.message(3)?.isRead, false)
        tab.reader.showThread()
        XCTAssertEqual(shown(tab.reader), ["3-", "2+", "1-"])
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
        XCTAssertEqual(tabs.map(\.rowID), [1, 4, 5])
        XCTAssertEqual(model.tabs.shortcutNumber(of: tabs[1]), 3)

        XCTAssertTrue(model.tabs.select(number: 1))
        XCTAssertNil(model.tabs.active)
        XCTAssertEqual(model.toolbarTitle, "Work · Inbox")
        XCTAssertTrue(model.tabs.select(number: 3))
        XCTAssertTrue(model.tabs.active === tabs[1])
        XCTAssertFalse(model.tabs.select(number: 9))
        XCTAssertTrue(model.tabs.active === tabs[1])

        XCTAssertTrue(model.tabs.closeActive())
        XCTAssertEqual(model.tabs.tabs.map(\.rowID), [1, 5])
        XCTAssertTrue(model.tabs.active === tabs[0], "the tab to the left")
        XCTAssertTrue(model.tabs.closeActive())
        XCTAssertNil(model.tabs.active, "no tab to the left: the mailbox")
        XCTAssertFalse(model.tabs.closeActive(), "Cmd+W on the mailbox closes the window as before")
        model.tabs.close(tabs[2])
        XCTAssertTrue(model.tabs.tabs.isEmpty)
        XCTAssertFalse(model.tabs.showsTabBar)
    }

    /// Shift+O opens the selected row in a new tab; choosing a mailbox in the
    /// sidebar goes back to the mailbox tab.
    func testOpenSelectedAndBackToTheMailbox() async throws {
        let model: AppModel = await makeModel(makeService())
        XCTAssertNotNil(model.unavailableReason(.openInNewTab), "nothing selected")
        await model.open(5)
        await model.perform(.openInNewTab)
        XCTAssertEqual(model.tabs.active?.reader.state.row?.id, 5)
        XCTAssertEqual(model.tabs.active.map { self.shown($0.reader) }, ["5+"])
        XCTAssertEqual(model.tabs.active?.reader.hiddenMessages.count, 0, "no Older messages row")

        await model.select(.mailbox(id: 11))

        XCTAssertNil(model.tabs.active)
        XCTAssertEqual(model.tabs.tabs.count, 1, "the mail tab stays open")
        XCTAssertEqual(model.toolbarTitle, "Work · Invoices")
    }

    /// The keys: Shift+O as a single key; Cmd+1…9 and Cmd+W as tab keys.
    func testTabKeys() {
        XCTAssertEqual(KeyboardMap.command(characters: "O", hasCommandLikeModifier: false), .openInNewTab)
        XCTAssertNil(KeyboardMap.command(characters: ";", hasCommandLikeModifier: false))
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
        XCTAssertEqual(service.ids(in: inbox), [4, 5], "the whole conversation")
        XCTAssertFalse(model.list.rows.contains { $0.id == 1 })
        XCTAssertNotNil(model.undo.offer)
    }
}
