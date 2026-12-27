import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// The menus while a compose window has the keyboard: they leave the
/// conversation in the main window alone.
@MainActor
final class ComposeWindowCommandsTests: XCTestCase {
    /// The commands that work from a compose window.
    private static let inCompose: [MailCommand] = [.compose, .sync, .addAccount, .openCommandPalette, .showActivity]

    /// A model with a conversation open and a new message's window in front.
    ///
    /// - Returns: The fake, the model and the new message.
    private func makeRig() async throws -> (FakeMailService, AppModel, ComposeModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.open(try XCTUnwrap(model.list.rows.first?.id))
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        return (service, model, draft)
    }

    /// Commands about mail or the main window are off in the menus while a
    /// compose window has the keyboard, and on again afterwards.
    func testMailCommandsAreOffInAComposeWindow() async throws {
        let (_, model, draft) = try await makeRig()
        let enabled: [MailCommand] = MailCommand.allCases.filter(model.menuEnables)
        for command in [MailCommand.archive, .trash, .toggleStar, .reply, .next, .print, .openInNewTab] {
            XCTAssertTrue(enabled.contains(command), "\(command) before")
        }

        model.compose.windowBecameKey(draft.id)
        for command in MailCommand.allCases {
            XCTAssertEqual(
                model.menuEnables(command), enabled.contains(command) && Self.inCompose.contains(command), "\(command)")
        }

        model.compose.windowLostKeyboard(draft.id)
        XCTAssertEqual(MailCommand.allCases.filter(model.menuEnables), enabled)
    }

    /// A key the menu bar still had as enabled does nothing to the conversation either.
    func testAMenuCommandDoesNotReachTheConversation() async throws {
        let (_, model, draft) = try await makeRig()
        let rows: [UInt64] = model.list.rows.map(\.id)
        model.compose.windowBecameKey(draft.id)
        await model.startFromMenu(.archive)?.value
        XCTAssertEqual(model.list.rows.map(\.id), rows)
        XCTAssertNil(model.undo.newest)

        model.compose.windowLostKeyboard(draft.id)
        await model.startFromMenu(.archive)?.value
        XCTAssertNotEqual(model.list.rows.map(\.id), rows)
        XCTAssertNotNil(model.undo.newest)

        model.compose.windowBecameKey(draft.id)
        await model.startFromMenu(.undo)?.value
        XCTAssertNotNil(model.undo.newest, "undoing mail waits for the main window")
        let drafts: Int = model.compose.models.count
        await model.startFromMenu(.compose)?.value
        XCTAssertEqual(model.compose.models.count, drafts + 1)
    }

    /// A held key equivalent acts once in the menus too.
    func testAHeldMenuKeyActsOnce() async throws {
        let (_, model, _) = try await makeRig()
        XCTAssertNil(model.startFromMenu(.archive, isARepeat: true))
        XCTAssertNil(model.startFromMenu(.undo, isARepeat: true))
        XCTAssertNotNil(model.startFromMenu(.next, isARepeat: true))
    }

    /// A message window keeps acting on its own conversation, also after a compose window was in front.
    func testAMessageWindowKeepsItsCommands() async throws {
        let (_, model, draft) = try await makeRig()
        let row: UInt64 = try XCTUnwrap(model.list.rows.first?.id)
        await model.openInWindow(row)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        model.compose.windowBecameKey(draft.id)
        model.compose.windowLostKeyboard(draft.id)
        model.messageWindows.focus(window.id)
        XCTAssertTrue(model.menuEnables(.archive))
        await model.startFromMenu(.archive)?.value
        XCTAssertTrue(model.messageWindows.windows.isEmpty, "it archived its own conversation")
    }

    /// The palette opens over the main window, which the user looks at then: its commands stay.
    func testThePaletteIsNotAffected() async throws {
        let (_, model, draft) = try await makeRig()
        model.compose.windowBecameKey(draft.id)
        let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.id == "command.archive" })
        XCTAssertNil(entry.disabledReason)
        XCTAssertNil(model.paletteEntries().first { $0.id == "templates.insert" }?.disabledReason)
    }

    /// With two compose windows the last one that got the keyboard counts,
    /// whichever reports first, until its draft is gone.
    func testTheCenterFollowsTheKeyboard() async throws {
        let (_, model, first) = try await makeRig()
        await model.perform(.compose)
        let second: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.id != first.id })
        let center: ComposeCenter = model.compose
        center.windowBecameKey(UUID())
        XCTAssertFalse(center.hasKeyboard, "an unknown window")
        center.windowBecameKey(first.id)
        center.windowBecameKey(second.id)
        center.windowLostKeyboard(first.id)
        XCTAssertTrue(center.hasKeyboard)
        center.remove(second.id)
        XCTAssertFalse(center.hasKeyboard)
    }

    /// The compose window reports the keyboard: a file panel in front of it
    /// keeps the menus off, another window turns them on.
    func testTheWindowReportsTheKeyboard() async throws {
        let (_, model, draft) = try await makeRig()
        let window: NSWindow = KeyPresses.makeWindow()
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ComposeWindow(model: draft, center: model.compose))
        window.layoutIfNeeded()
        try await waitUntil { window.isMovableByWindowBackground }

        becomeKey(window)
        try await waitUntil { model.compose.hasKeyboard }
        XCTAssertFalse(model.menuEnables(.archive))

        becomeKey(NSPanel())
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.compose.hasKeyboard)

        becomeKey(NSWindow())
        try await waitUntil { !model.compose.hasKeyboard }
        XCTAssertTrue(model.menuEnables(.archive))
    }

    /// What macOS opens over the compose window and gives the keyboard, such
    /// as the contacts under To, Cc and Bcc, is a window of its own, and no
    /// panel: the menus stay off for it and for what it opens in turn. They are
    /// on for a window that belongs to another one, and once the compose window is closed.
    func testWhatBelongsToTheWindowKeepsTheMenusOff() async throws {
        let (_, model, draft) = try await makeRig()
        let enabled: [MailCommand] = MailCommand.allCases.filter(model.menuEnables)
        let window: NSWindow = KeyPresses.makeWindow()
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ComposeWindow(model: draft, center: model.compose))
        window.layoutIfNeeded()
        try await waitUntil { window.isMovableByWindowBackground }
        becomeKey(window)
        try await waitUntil { model.compose.hasKeyboard }

        let popover: NSWindow = KeyPresses.makeWindow()
        let inPopover: NSWindow = KeyPresses.makeWindow()
        window.addChildWindow(popover, ordered: .above)
        popover.addChildWindow(inPopover, ordered: .above)
        for (name, belonging) in [("a popover", popover), ("a popover's own", inPopover)] {
            becomeKey(belonging)
            try await Task.sleep(for: .milliseconds(50))
            for command in MailCommand.allCases {
                XCTAssertEqual(
                    model.menuEnables(command), enabled.contains(command) && Self.inCompose.contains(command),
                    "\(command) with \(name)")
            }
        }
        popover.removeChildWindow(inPopover)
        window.removeChildWindow(popover)

        let main: NSWindow = KeyPresses.makeWindow()
        main.addChildWindow(popover, ordered: .above)
        becomeKey(popover)
        try await waitUntil { !model.compose.hasKeyboard }
        XCTAssertEqual(MailCommand.allCases.filter(model.menuEnables), enabled, "a popover of another window")

        becomeKey(window)
        try await waitUntil { model.compose.hasKeyboard }
        window.contentView = nil
        try await waitUntil { !model.compose.hasKeyboard }
        XCTAssertEqual(MailCommand.allCases.filter(model.menuEnables), enabled, "the compose window is gone")
    }

    /// Tell the app that a window got the keyboard, as AppKit does (a test's window never gets it).
    ///
    /// - Parameter window: The window.
    private func becomeKey(_ window: NSWindow) {
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    /// Wait for a condition, for at most five seconds.
    ///
    /// - Parameter condition: What to wait for.
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
