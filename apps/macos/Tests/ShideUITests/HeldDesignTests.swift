import AppKit
import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// The approved held designs: the g i sequence, z and o, the Remote content
/// pane's sender list with undo, and the tab bar's overflow rules.
@MainActor
final class HeldDesignTests: XCTestCase {
    // MARK: Keys

    /// g then i within a second goes to the inbox; another key cancels and
    /// is handled as usual; a late i is just i; modified keys never start it.
    func testGoToInboxSequence() {
        let start: Date = Date(timeIntervalSince1970: 1_000)
        var sequence: KeySequence = KeySequence()
        XCTAssertEqual(sequence.resolve(characters: "g", hasCommandLikeModifier: false, now: start), .pending)
        XCTAssertEqual(sequence.resolve(characters: "i", hasCommandLikeModifier: false, now: start.addingTimeInterval(0.5)), .command(.goToInbox))
        XCTAssertEqual(sequence.resolve(characters: "i", hasCommandLikeModifier: false, now: start.addingTimeInterval(0.6)), .passThrough)

        XCTAssertEqual(sequence.resolve(characters: "g", hasCommandLikeModifier: false, now: start), .pending)
        XCTAssertEqual(sequence.resolve(characters: "j", hasCommandLikeModifier: false, now: start.addingTimeInterval(0.2)), .command(.next))

        XCTAssertEqual(sequence.resolve(characters: "g", hasCommandLikeModifier: false, now: start), .pending)
        XCTAssertEqual(sequence.resolve(characters: "i", hasCommandLikeModifier: false, now: start.addingTimeInterval(1.5)), .passThrough)

        XCTAssertEqual(sequence.resolve(characters: "g", hasCommandLikeModifier: true, now: start), .passThrough)
        XCTAssertEqual(sequence.resolve(characters: "e", hasCommandLikeModifier: false, now: start), .command(.archive))
    }

    /// z undoes like ⌘Z, o opens the conversation; neither while typing.
    func testSingleKeys() {
        XCTAssertEqual(KeyboardMap.command(characters: "z", hasCommandLikeModifier: false), .undo)
        XCTAssertEqual(KeyboardMap.command(characters: "o", hasCommandLikeModifier: false), .openConversation)
        XCTAssertEqual(KeyboardMap.command(characters: "O", hasCommandLikeModifier: false), .openInNewTab)
        XCTAssertNil(KeyCommandMonitor.command(characters: "z", modifiers: [], isTyping: true))
        XCTAssertNil(KeyCommandMonitor.command(characters: "o", modifiers: [], isTyping: true))
    }

    /// A model with two conversations in the inbox and a folder.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Invoices", kind: .folder)
        service.addMessages([1, 2], to: 10)
        service.addMessages([3], to: 11)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// g i shows All inboxes in the mailbox tab.
    func testGoToInbox() async {
        let (_, model) = await makeApp()
        await model.select(.mailbox(id: 11))
        await model.openInNewTab(3)
        XCTAssertNotNil(model.tabs.active)

        await model.perform(.goToInbox)

        XCTAssertNil(model.tabs.active)
        XCTAssertEqual(model.sidebar.selection, .smart(.allInboxes))
    }

    /// o opens the selected row (the first when none is) and gives the list the keyboard.
    func testOpenConversation() async {
        let (_, model) = await makeApp()
        XCTAssertNil(model.list.selectedID)
        await model.perform(.openConversation)
        XCTAssertEqual(model.list.selectedID, 1)
        XCTAssertEqual(model.reader.state.row?.id, 1)
        XCTAssertEqual(model.focusRequest, .list)
    }

    /// z undoes the last action.
    func testUndoWithZ() async {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.perform(.archive)
        XCTAssertFalse(service.ids(in: 10).contains(1))
        await model.perform(KeyboardMap.command(characters: "z", hasCommandLikeModifier: false) ?? .sync)
        XCTAssertTrue(service.ids(in: 10).contains(1))
    }

    // MARK: Remote content

    /// The list comes from the core, sorted; Remove stops the rule at once
    /// and offers undo, which restores it; open bodies from that sender render again.
    func testRemoteSenders() async throws {
        let (service, model) = await makeApp()
        try service.setRemoteSender(address: "news@b.example", always: true)
        try service.setRemoteSender(address: "hello@a.example", always: true)
        service.setRemote(images: 2, trackers: 0, sender: "hello@a.example", for: 1)
        await model.open(1)
        XCTAssertEqual(renderedState(model.reader), .alwaysForSender)

        await model.remoteSenders.load()
        XCTAssertEqual(model.remoteSenders.addresses, ["hello@a.example", "news@b.example"])

        await model.removeRemoteSender("hello@a.example")

        XCTAssertEqual(model.remoteSenders.addresses, ["news@b.example"])
        XCTAssertEqual(service.remoteSenderCalls.last?.address, "hello@a.example")
        XCTAssertEqual(service.remoteSenderCalls.last?.always, false)
        XCTAssertEqual(renderedState(model.reader), .blocked, "the open body renders again")
        XCTAssertEqual(model.undo.offer?.kind, .remoteSender(address: "hello@a.example"))
        XCTAssertEqual(model.undo.offer?.label, "Removed hello@a.example")

        await model.perform(.undo)

        XCTAssertEqual(service.remoteSenderCalls.last?.always, true)
        XCTAssertEqual(model.remoteSenders.addresses, ["hello@a.example", "news@b.example"])
        XCTAssertEqual(renderedState(model.reader), .alwaysForSender)
        XCTAssertNil(model.undo.offer)
    }

    /// The remote content state of the reader's only message.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The state, or `nil` before the body renders.
    private func renderedState(_ reader: ReaderModel) -> RemoteLoading? {
        guard case .loaded(let body) = reader.state.messages.first?.body else {
            return nil
        }
        return body.remote
    }

    // MARK: Tabs

    /// Tabs share the width from 220 down to 124; below 160 the keys hide and
    /// only the active tab keeps its close icon; past 124 the bar scrolls; the
    /// menu button shows whenever tabs are narrower than 220.
    func testTabOverflow() {
        let roomy: TabBarLayout = TabBarLayout(available: 1184, count: 3)
        XCTAssertEqual(roomy.tabWidth, 220)
        XCTAssertFalse(roomy.showsMenu)
        XCTAssertTrue(roomy.showsKeys)
        XCTAssertFalse(roomy.scrolls)

        let shared: TabBarLayout = TabBarLayout(available: 1184, count: 6)
        XCTAssertTrue(shared.showsMenu)
        XCTAssertEqual(shared.tabWidth, (1184 - 32 - 5 * 4) / 6)
        XCTAssertTrue(shared.showsKeys, "188 wide")

        let narrow: TabBarLayout = TabBarLayout(available: 1184, count: 8)
        XCTAssertLessThan(narrow.tabWidth, 160)
        XCTAssertFalse(narrow.showsKeys)
        XCTAssertTrue(narrow.showsClose(isActive: true, isHovered: false))
        XCTAssertFalse(narrow.showsClose(isActive: false, isHovered: false))
        XCTAssertTrue(narrow.showsClose(isActive: false, isHovered: true))
        XCTAssertTrue(shared.showsClose(isActive: false, isHovered: false))

        let crowded: TabBarLayout = TabBarLayout(available: 1184, count: 12)
        XCTAssertEqual(crowded.tabWidth, 124)
        XCTAssertTrue(crowded.scrolls)
        XCTAssertTrue(crowded.showsMenu)
    }

    /// ⌘1–8 pick tabs 1–8, ⌘9 the last; keys show for those tabs only.
    func testCommandNineIsLast() async {
        let (service, model) = await makeApp()
        for id in UInt64(20)...UInt64(29) {
            service.addMessages([id], to: 10)
        }
        await model.loadInitialState()
        for id in UInt64(20)...UInt64(29) {
            await model.openInNewTab(id)
        }
        let tabs: [MailTab] = model.tabs.tabs
        XCTAssertEqual(tabs.count, 10)
        XCTAssertTrue(model.tabs.select(number: 9))
        XCTAssertTrue(model.tabs.active === tabs.last)
        XCTAssertTrue(model.tabs.select(number: 8))
        XCTAssertTrue(model.tabs.active === tabs[6])
        XCTAssertEqual(model.tabs.shortcutNumber(of: tabs[6]), 8)
        XCTAssertNil(model.tabs.shortcutNumber(of: tabs[7]))
        XCTAssertEqual(model.tabs.shortcutNumber(of: tabs[9]), 9)
        model.tabs.selectMailbox()
        model.tabs.close(tabs[9])
        XCTAssertTrue(model.tabs.select(number: 9))
        XCTAssertTrue(model.tabs.active === tabs[8], "the new last tab")
    }
}
