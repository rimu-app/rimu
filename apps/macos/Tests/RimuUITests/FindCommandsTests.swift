import AppKit
import Carbon.HIToolbox
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Find in message as commands and keys: where it can run, what Esc closes,
/// and the find field's own keys.
@MainActor
final class FindCommandsTests: XCTestCase {
    /// `⌘F`, `⌘G` and `⇧⌘G` in every preset, as the Edit menu's items.
    func testKeysInEveryPreset() {
        let expected: [(MailCommand, String, String, KeyboardShortcut)] = [
            (.findInMessage, "Find in Message", "⌘F", KeyboardShortcut("f", modifiers: .command)),
            (.findNextMatch, "Find Next", "⌘G", KeyboardShortcut("g", modifiers: .command)),
            (.findPreviousMatch, "Find Previous", "⇧⌘G", KeyboardShortcut("g", modifiers: [.command, .shift])),
        ]
        for preset in KeymapPreset.allCases {
            for (command, title, label, shortcut) in expected {
                XCTAssertEqual(command.menuTitle(in: preset), title)
                XCTAssertEqual(command.shortcutLabel(in: preset), label, "\(preset)")
                XCTAssertEqual(command.menuShortcut(in: preset), shortcut, "\(preset)")
            }
            XCTAssertEqual(
                ShortcutTable.groups(for: preset).flatMap(\.rows).first { $0.label == "Find in message" }?.keys, ["⌘F"])
        }
        XCTAssertTrue(AppModel.runsInMessageWindow(.findInMessage))
        XCTAssertFalse(AppModel.runsInComposeWindow(.findInMessage))
    }

    /// The field takes Return, Shift-Return and Esc, and leaves every other key alone.
    func testFieldKeys() {
        XCTAssertEqual(FindKey.from(characters: "\r", modifiers: []), .next)
        XCTAssertEqual(FindKey.from(characters: "\u{3}", modifiers: [.numericPad]), .next)
        XCTAssertEqual(FindKey.from(characters: "\r", modifiers: [.shift]), .previous)
        XCTAssertEqual(FindKey.from(characters: "\u{1B}", modifiers: []), .close)
        XCTAssertNil(FindKey.from(characters: "\r", modifiers: [.command]))
        XCTAssertNil(FindKey.from(characters: "j", modifiers: []))
        XCTAssertNil(FindKey.from(characters: KeyCommandMonitor.downArrow, modifiers: [.function]))
    }

    /// Nothing open, several selected: the command says why and shows no bar.
    func testWhereItCannotRun() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        model.reader.clear()
        XCTAssertEqual(model.unavailableReason(.findInMessage), "Open a message first")
        XCTAssertEqual(model.unavailableReason(.findNextMatch), "Find in a message first")
        await model.perform(.findInMessage)
        XCTAssertFalse(model.reader.find.isOpen)
        let id: UInt64 = try XCTUnwrap(model.list.rows.first?.id)
        await model.open(id)
        XCTAssertTrue(model.canPerform(.findInMessage))
        XCTAssertFalse(model.canPerform(.findNextMatch))
    }

    /// Esc closes the bar before it clears a search, and in the search field clears the search.
    func testEscClosesTheBarFirst() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        let id: UInt64 = try XCTUnwrap(model.list.rows.first?.id)
        await model.open(id)
        await model.perform(.findInMessage)
        XCTAssertTrue(model.reader.find.isOpen)
        XCTAssertTrue(model.canPerform(.clearSearch))
        model.searchFieldFocused = true
        XCTAssertNil(model.findToLeave, "Esc is the search field's while it is edited")
        model.searchFieldFocused = false
        await model.perform(.clearSearch)
        XCTAssertFalse(model.reader.find.isOpen)
        XCTAssertFalse(model.canPerform(.clearSearch))
        XCTAssertNotNil(model.list.selectedID, "the message stays open")
    }

    /// The bar belongs to one conversation: a refresh keeps it, another conversation and an empty pane close it.
    func testAnotherConversationClosesTheBar() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        let id: UInt64 = try XCTUnwrap(model.list.rows.first?.id)
        await model.open(id)
        await model.perform(.findInMessage)
        model.reader.find.setQuery("invoice")
        if let row = model.reader.state.row {
            model.reader.refresh(row)
        }
        XCTAssertTrue(model.reader.find.isOpen)
        model.reader.clear()
        XCTAssertFalse(model.reader.find.isOpen)
        XCTAssertEqual(model.reader.find.query, "")
    }

    /// In a message window the commands and Esc are about that window's own bar.
    func testMessageWindowHasItsOwnBar() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        let id: UInt64 = try XCTUnwrap(model.list.rows.first?.id)
        await model.open(id)
        await model.openInWindow(id)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        model.messageWindows.focus(window.id)
        await model.perform(.findInMessage)
        XCTAssertTrue(window.reader.find.isOpen)
        XCTAssertFalse(model.reader.find.isOpen)
        await model.perform(.clearSearch)
        XCTAssertFalse(window.reader.find.isOpen)
    }

    /// While the find field is edited its keys go to it alone: Down does
    /// not open a search result, letters are typed, `⌘W` still closes a tab.
    func testMonitorHandsTheFieldItsKeys() throws {
        let window: NSWindow = KeyPresses.makeWindow()
        defer { window.close() }
        let field: NSTextField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(window.firstResponder is NSTextView)
        let monitor: KeyCommandMonitor = KeyCommandMonitor()
        monitor.window = window
        var keys: [FindKey] = []
        var others: [String] = []
        monitor.findOwnsTyping = { true }
        monitor.findKey = { keys.append($0); return true }
        monitor.start(
            perform: { others.append("\($0)") }, leaveSearch: { others.append("leaveSearch") },
            searchKey: { others.append("\($0)"); return true }, tabKey: { others.append("\($0)"); return true },
            threadKey: { _ in others.append("thread"); return true })
        defer { monitor.stop() }
        try KeyPresses.press("\r", keyCode: kVK_Return, in: window)
        try KeyPresses.press("\r", keyCode: kVK_Return, modifiers: .shift, in: window)
        try KeyPresses.press("j", keyCode: kVK_ANSI_J, in: window)
        try KeyPresses.press(KeyCommandMonitor.downArrow, keyCode: kVK_DownArrow, modifiers: .function, in: window)
        try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: window)
        XCTAssertEqual(keys, [.next, .previous, .close])
        XCTAssertEqual(others, [])
    }
}
