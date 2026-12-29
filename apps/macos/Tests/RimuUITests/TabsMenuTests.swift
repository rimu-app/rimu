import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The All tabs menu (Figma 130:10456) and the sender-removed undo toast.
@MainActor
final class TabsMenuTests: XCTestCase {
    /// A model with eleven inbox messages, each opened in its own tab.
    ///
    /// - Parameter tabs: How many mail tabs to open.
    /// - Returns: The model.
    private func makeModel(tabs: Int) async -> AppModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages((1...UInt64(20)).map { $0 }, to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        for id in 0..<tabs {
            await model.openInNewTab(UInt64(id + 1))
        }
        return model
    }

    /// One row per tab in order: the mailbox first; keys ⌘1–⌘8, ⌘9 on the
    /// last tab, none for later tabs that are not last; the shown tab is marked.
    func testRowsAndKeys() async {
        let model: AppModel = await makeModel(tabs: 10)
        let rows: [TabsMenuRow] = model.tabsMenuRows
        XCTAssertEqual(rows.count, 11)
        XCTAssertEqual(rows[0].icon, model.mailboxTabIcon)
        XCTAssertEqual(rows[0].title, model.mailboxTabTitle)
        XCTAssertEqual(rows[1].icon, .mail)
        XCTAssertEqual(rows[1].title, "Subject 1")
        XCTAssertEqual(rows.map(\.key), ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6", "⌘7", "⌘8", nil, nil, "⌘9"])
        XCTAssertEqual(rows.filter(\.isActive).count, 1)
        XCTAssertTrue(rows[10].isActive, "the last opened tab is shown")
    }

    /// Opening focuses the shown tab; Up/Down move within the rows; Return
    /// shows the focused tab and closes; Esc closes without switching.
    func testKeyboard() async {
        let model: AppModel = await makeModel(tabs: 3)
        let tabs: TabsModel = model.tabs
        tabs.openMenu()
        XCTAssertTrue(tabs.isMenuOpen)
        XCTAssertEqual(tabs.menuFocus, 3)
        tabs.moveMenuFocus(by: 1)
        XCTAssertEqual(tabs.menuFocus, 3, "stops at the end")
        tabs.moveMenuFocus(by: -2)
        XCTAssertEqual(tabs.menuFocus, 1)
        tabs.chooseMenuFocus()
        XCTAssertFalse(tabs.isMenuOpen)
        XCTAssertTrue(tabs.active === tabs.tabs[0])

        tabs.openMenu()
        XCTAssertEqual(tabs.menuFocus, 1)
        tabs.moveMenuFocus(by: -5)
        XCTAssertEqual(tabs.menuFocus, 0)
        tabs.closeMenu()
        XCTAssertFalse(tabs.isMenuOpen)
        XCTAssertTrue(tabs.active === tabs.tabs[0], "Esc switches nothing")

        tabs.openMenu()
        tabs.chooseMenuRow(0)
        XCTAssertNil(tabs.active, "a click on the first row shows the mailbox")
        XCTAssertFalse(tabs.isMenuOpen)
    }

    /// The menu grows with its rows up to twelve, then scrolls; padding stays 6.
    func testHeightCap() {
        XCTAssertEqual(TabsMenuLayout.height(rows: 3), 3 * 34.5 + 12)
        XCTAssertEqual(TabsMenuLayout.height(rows: 12), 12 * 34.5 + 12)
        XCTAssertEqual(TabsMenuLayout.height(rows: 20), 12 * 34.5 + 12)
        XCTAssertFalse(TabsMenuLayout.scrolls(rows: 12))
        XCTAssertTrue(TabsMenuLayout.scrolls(rows: 13))
    }

    /// Every menu and popover of the main window turns the window's shortcuts off while it is open.
    func testEveryOverlaySuspendsShortcuts() async {
        for overlay in WindowOverlay.allCases {
            let model: AppModel = await makeModel(tabs: 2)
            XCTAssertFalse(model.suspendsWindowShortcuts, "\(overlay): closed")
            XCTAssertFalse(overlay.isOpen(in: model))
            switch overlay {
            case .palette:
                model.palette.open(entries: [], context: nil)
            case .tabsMenu:
                model.tabs.openMenu()
            case .movePicker:
                model.movePicker = MovePickerModel(rows: [], accountID: 1, accountName: "Test", accountIndex: 0, destinations: [], place: CommandPlace(tab: nil, source: .none, window: model.mainWindow))
            case .sortMenu:
                model.sortMenu = SortMenuState(highlighted: .relevance)
            case .rowMenu:
                model.rowMenu = RowMenuState(target: .conversation(1), entries: [], point: .zero)
            case .snoozePicker:
                model.snoozePicker = SnoozePickerState(rows: [], place: .window, now: Date())
            case .trackersPopover:
                model.reader.trackersPopover = 1
            case .whyPopover:
                model.reader.whyPopover = 1
            case .remoteContentPopover:
                model.reader.remoteContentPopover = 1
            case .unsubscribePopover:
                model.reader.unsubscribePopover = 1
            case .translationMenu:
                model.reader.translationMenu = 1
            case .inviteMenu:
                model.reader.inviteMenu = 1
            case .messageMenu:
                model.reader.messageMenu = MessageMenuState(messageID: 1, entries: MessageMenu.entries(messageCount: 1))
            case .folderDeleteDialog:
                let restore: DeletedFolder = DeletedFolder(
                    accountID: 1, parentID: nil, isTopLevel: true, serverName: "Receipts", path: "Receipts",
                    name: "Receipts", isLabel: false)
                model.folderDelete = FolderDeleteRequest(
                    accountID: 1, mailboxID: 1, path: "Receipts", name: "Receipts", isLabel: false,
                    summary: FolderDeleteSummary(conversations: 3, subfolders: [], rules: 0), restore: restore)
            case .deletionDialog:
                model.deletion.ask(
                    DeletionRequest(
                        subject: .trash, plan: DeletionPlanInfo(messages: 1, bytes: 1, skipped: 0, parts: []), rows: [],
                        place: CommandPlace(tab: nil, source: .none, window: model.mainWindow)))
            case .quitDialog:
                Task { await model.quitQuestion.ask(QuitQuestion(subject: "Plan", reason: "Not enough disk space.")) }
                try? await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
            }
            XCTAssertTrue(overlay.isOpen(in: model), "\(overlay)")
            XCTAssertTrue(model.suspendsWindowShortcuts, "\(overlay): open")
            overlay.close(in: model)
            XCTAssertFalse(overlay.isOpen(in: model), "\(overlay): closed again")
        }
    }

    /// Left and Right belong to a focused control, and to the list only when a row is selected.
    func testArrowsAreLeftToAFocusedControl() async {
        XCTAssertTrue(KeyCommandMonitor.ownsArrows(NSTextView()))
        XCTAssertTrue(KeyCommandMonitor.ownsArrows(NSDatePicker()))
        XCTAssertTrue(KeyCommandMonitor.ownsArrows(NSButton()))
        XCTAssertFalse(KeyCommandMonitor.ownsArrows(NSView()))
        XCTAssertFalse(KeyCommandMonitor.ownsArrows(nil))
        let model: AppModel = await makeModel(tabs: 0)
        model.list.select(nil)
        XCTAssertFalse(model.usesThreadKey(.expand), "nothing selected: the key goes on")
        XCTAssertFalse(model.usesThreadKey(.collapse))
    }

    /// While the menu is open the main window's single-key shortcuts are off.
    func testShortcutsSuspended() async {
        let model: AppModel = await makeModel(tabs: 2)
        XCTAssertFalse(model.suspendsWindowShortcuts)
        model.tabs.openMenu()
        XCTAssertTrue(model.suspendsWindowShortcuts)
        model.tabs.closeMenu()
        model.palette.open(entries: [], context: nil)
        XCTAssertTrue(model.suspendsWindowShortcuts)
    }

    /// Removing a sender offers "Removed <address>" with the check icon and the z key.
    func testSenderRemovedToast() {
        let offer: UndoOffer = UndoOffer(kind: .remoteSender(address: "hello@northside.example"), label: "Removed hello@northside.example")
        XCTAssertEqual(UndoToastStyle(offer: offer).icon, .check)
        XCTAssertEqual(UndoToastStyle(offer: offer).iconColor, Palette.success)
        XCTAssertEqual(UndoToastStyle.key, "z")
        XCTAssertEqual(UndoToastStyle(offer: UndoOffer(kind: .move(.single(1), messageID: 1), label: "Archived")).icon, nil)
        XCTAssertEqual(UndoToastStyle(offer: UndoOffer(kind: .send(outboxID: 1), label: "Sending…")).icon, .send)
        XCTAssertEqual(RemoteSenderText.removed("hello@northside.example"), "Removed hello@northside.example")
        XCTAssertTrue(UndoToastStyle.showsInSettings(offer))
        XCTAssertFalse(UndoToastStyle.showsInSettings(UndoOffer(kind: .move(.single(1), messageID: 1), label: "Archived")))
    }
}
