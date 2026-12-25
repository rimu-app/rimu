import AppKit
import Carbon
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// What is typed early belongs to one opening of an editor: not to the
/// text a draft is moving away from, nor to the same draft opened again.
@MainActor
final class EditorOpeningTests: XCTestCase {
    /// A reply to message 1 of the conversation, with "a" in it.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - isOpen: Whether its box is open; else it is saved and closed.
    /// - Returns: The model and the reply.
    private func makeReply(_ service: FakeMailService, isOpen: Bool) async throws -> (AppModel, QuickReplyModel) {
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply, to: 1)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("a")
        if !isOpen {
            model.closeQuickReply()
            try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID != nil }
        }
        return (model, quick)
    }

    /// ⌘O while the box still has the keyboard: the keys wait for the window, and Esc ends that.
    func testTheFullEditorHasTheKeysFromTheChordOn() async throws {
        for isGivenUp in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let (model, quick) = try await makeReply(service, isOpen: true)
            let keys: KeyWindow = KeyWindow(model)
            defer { keys.close() }
            try keys.focusBox()
            try await QuickReplyFixtures.waitUntil { !model.suspendsWindowShortcuts }
            model.openQuickReplyInFullEditor()
            XCTAssertTrue(keys.window.firstResponder === keys.text)
            try keys.type("x")
            XCTAssertEqual(keys.text.string, "")
            if isGivenUp {
                try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: keys.window)
                XCTAssertFalse(model.suspendsWindowShortcuts)
            }
            let own: ComposeKeyWindow = ComposeKeyWindow(model, draft: quick.compose.id)
            defer { own.close() }
            model.compose.windowBecameKey(quick.compose.id)
            own.window.makeFirstResponder(own.text)
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(own.text.string, isGivenUp ? "" : "x")
            XCTAssertEqual(keys.text.string, "")
        }
    }

    /// The same in the app's own window.
    func testTheFullEditorInTheRealWindow() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let window: NSWindow = makeWindow(model)
        defer { window.close() }
        await model.start(.reply).value
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        try await QuickReplyFixtures.waitUntil { window.firstResponder is NSTextView && !model.suspendsWindowShortcuts }
        try type("a", in: window)
        model.openQuickReplyInFullEditor()
        try type("x", in: window)
        let id: UUID = quick.compose.id
        XCTAssertFalse(quick.userText.contains("x"))
        let own: ComposeKeyWindow = ComposeKeyWindow(model, draft: id)
        defer { own.close() }
        model.compose.windowBecameKey(id)
        own.window.makeFirstResponder(own.text)
        try await QuickReplyFixtures.waitUntil { own.text.string == "x" }
    }

    /// A reply that goes into its own window before its box had the
    /// keyboard takes along what was typed for it, in order.
    func testAMovingDraftTakesItsKeysAlong() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        await model.start(.reply).value
        let id: UUID = try XCTUnwrap(model.reader.quickReply).compose.id
        try keys.type("1")
        model.openQuickReplyInFullEditor()
        try keys.type("2")
        let own: ComposeKeyWindow = ComposeKeyWindow(model, draft: id)
        defer { own.close() }
        model.compose.windowBecameKey(id)
        own.window.makeFirstResponder(own.text)
        try await QuickReplyFixtures.waitUntil { own.text.string == "12" }
    }

    /// A reply closed before it had the keyboard and opened again: only what
    /// was typed for this opening is in it.
    func testAReplyOpenedAgainGetsNothingOfTheTimeBefore() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let (model, quick) = try await makeReply(service, isOpen: false)
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        await model.start(.reply).value
        XCTAssertTrue(model.reader.quickReply === quick)
        try keys.type("old")
        model.closeQuickReply()
        await model.start(.reply).value
        try keys.type("new")
        try keys.focusBox()
        try await QuickReplyFixtures.waitUntil { !model.suspendsWindowShortcuts }
        XCTAssertEqual(keys.text.string, "new")
    }

    /// The app's main window, off screen.
    ///
    /// - Parameter model: The app.
    /// - Returns: The window.
    private func makeWindow(_ model: AppModel) -> NSWindow {
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.contentView = NSHostingView(rootView: MainWindow(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// Type letters in a window.
    ///
    /// - Parameters:
    ///   - letters: The letters.
    ///   - window: The window.
    private func type(_ letters: String, in window: NSWindow) throws {
        for letter in letters {
            try KeyPresses.press(String(letter), keyCode: kVK_ANSI_E, in: window)
        }
    }
}
