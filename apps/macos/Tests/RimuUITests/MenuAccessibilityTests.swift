import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// What VoiceOver is told about the app's overlay menus: what an item says
/// when highlighted, that the highlight is announced, a Settings pop-up's
/// label and value, and that a hosted menu exposes its items as buttons.
@MainActor
final class MenuAccessibilityTests: XCTestCase {
    /// What `Announcer` said during a test.
    private var said: [String] = []
    /// The announcer's real output, put back after each test.
    private var originalPost: (@MainActor (String) -> Void)?

    /// Record announcements instead of posting them.
    override func setUp() async throws {
        try await super.setUp()
        said = []
        originalPost = Announcer.post
        Announcer.post = { [weak self] text in self?.said.append(text) }
    }

    /// Put the announcer's real output back.
    override func tearDown() async throws {
        if let originalPost {
            Announcer.post = originalPost
        }
        try await super.tearDown()
    }

    // MARK: Spoken text

    /// A title with a time or key at its right says both; without one, the title alone.
    func testSpokenTitleJoinsTitleAndTrailingText() {
        XCTAssertEqual(MenuAccessibility.spokenTitle("Tomorrow", trailing: "Mon 08:00"), "Tomorrow, Mon 08:00")
        XCTAssertEqual(MenuAccessibility.spokenTitle("Pick Date and Time…", trailing: nil), "Pick Date and Time…")
        XCTAssertEqual(MenuAccessibility.spokenTitle("Archive", trailing: " "), "Archive")
    }

    /// Keycaps are read as words: modifiers and special keys by name, letters upper-cased.
    func testSpokenKeyNamesGlyphs() {
        XCTAssertEqual(MenuAccessibility.spokenKey("e"), "E")
        XCTAssertEqual(MenuAccessibility.spokenKey("⌘↩"), "Command Return")
        XCTAssertEqual(MenuAccessibility.spokenKey("⇧⌘J"), "Shift Command J")
        XCTAssertEqual(MenuAccessibility.spokenKey("esc"), "Escape")
        XCTAssertEqual(MenuAccessibility.spokenKey("Enter"), "Return")
        XCTAssertEqual(MenuAccessibility.spokenKey("!"), "!")
    }

    // MARK: Announcing the highlight

    /// The item the highlight reaches is said once; the one it leaves and an unchanged one say nothing.
    func testHighlightIsAnnouncedOnlyWhenItArrives() {
        MenuAccessibility.announceHighlight(from: false, to: true, spoken: "Tomorrow, Mon 08:00")
        MenuAccessibility.announceHighlight(from: true, to: false, spoken: "Later Today, 18:00")
        MenuAccessibility.announceHighlight(from: true, to: true, spoken: "Next Week, Mon 08:00")
        MenuAccessibility.announceHighlight(from: false, to: false, spoken: "This Weekend, Sat 08:00")
        XCTAssertEqual(said, ["Tomorrow, Mon 08:00"])
    }

    /// A command palette result says its title, why it is unavailable and its key.
    func testPaletteResultSpokenText() {
        let archive: PaletteEntry = PaletteEntry(
            id: "archive", title: "Archive", icon: .archive, shortcut: "e", section: .actions,
            action: .command(.archive), disabledReason: nil)
        let reply: PaletteEntry = PaletteEntry(
            id: "reply", title: "Reply", icon: .reply, shortcut: "⌘R", section: .actions,
            action: .command(.reply), disabledReason: "No message is open")
        let plain: PaletteEntry = PaletteEntry(
            id: "inbox", title: "Inbox", icon: .inbox, shortcut: nil, section: .goTo, action: .command(.archive),
            disabledReason: nil)
        XCTAssertEqual(CommandPaletteView.spoken(archive), "Archive, E")
        XCTAssertEqual(CommandPaletteView.spoken(reply), "Reply, No message is open, Command R")
        XCTAssertEqual(CommandPaletteView.spoken(plain), "Inbox")
    }

    // MARK: Settings pop-ups

    /// With the setting's name, the button reads the name as its label and the value as its value.
    func testPopUpButtonLabelAndValue() {
        let named: PopUpButtonAccessibility = PopUpButtonAccessibility(name: "Undo send", title: "10 seconds")
        XCTAssertEqual(named.label, "Undo send")
        XCTAssertEqual(named.value, "10 seconds")
        let unnamed: PopUpButtonAccessibility = PopUpButtonAccessibility(name: nil, title: "10 seconds")
        XCTAssertEqual(unnamed.label, "10 seconds")
        XCTAssertNil(unnamed.value)
    }

    /// Every General menu has a name to read (the row's title).
    func testEveryGeneralMenuHasAName() {
        let menus: [GeneralMenu] = [
            .newMailAccount, .undoSend, .quotedMessages, .signaturePosition(accountID: 1), .emailFont, .textSize,
            .translateTo, .addReadLanguage, .addAlwaysLanguage,
        ]
        for menu in menus {
            XCTAssertFalse(menu.accessibilityName.isEmpty, "\(menu)")
        }
        XCTAssertEqual(GeneralMenu.undoSend.accessibilityName, "Undo send")
        XCTAssertEqual(GeneralMenu.signaturePosition(accountID: 3).accessibilityName, SignatureText.positionRow)
    }

    /// Every rule editor menu has a name to read.
    func testEveryRuleEditorMenuHasAName() {
        let id: UUID = UUID()
        let menus: [RuleEditorMenu] = [.account, .mode, .field(id), .test(id), .action(id), .mailbox(id)]
        XCTAssertEqual(Set(menus.map(\.accessibilityName)).count, menus.count)
    }

    // MARK: A hosted menu

    /// A hosted pop-up menu is one group named after the setting, with each row a button labelled by its title.
    func testHostedPopUpMenuExposesNamedButtons() async throws {
        let rows: [GeneralMenuRow] = [
            GeneralMenuRow(title: "Off", dotIndex: nil, isCurrent: false),
            GeneralMenuRow(title: "10 seconds", dotIndex: nil, isCurrent: true),
        ]
        let menu: PopUpMenu = PopUpMenu(
            rows: rows, highlighted: 1, accessibilityName: "Undo send", onHover: { _ in }, onChoose: { _ in })
        let elements: [NSObject] = try await HostedAccessibility.open(
            NSHostingView(rootView: menu), size: CGSize(width: 240, height: 120), in: self)
        let labels: [String] = elements.compactMap(\.spokenLabel)
        XCTAssertTrue(labels.contains("Undo send"), "the menu is a group named after the setting: \(labels)")
        let buttons: [String] = elements.filter { $0.spokenRole == .button }.compactMap(\.spokenLabel)
        XCTAssertEqual(buttons, ["Off", "10 seconds"])
    }
}
