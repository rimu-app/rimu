import AppKit
import Carbon
import SwiftUI
import XCTest

@testable import RimuUI

/// Esc with Vim mode, as the keys arrive in a mail window and a compose
/// window: the text has it first, then a quick reply closes and a compose
/// window stays.
@MainActor
final class VimEscapeTests: XCTestCase {
    /// The text of a draft with Vim mode.
    struct Text: View {
        /// The draft.
        let model: ComposeModel
        /// Whether Vim mode is on.
        let usesVimMode: Bool

        /// The editor.
        var body: some View {
            MarkdownEditor(
                text: model.draft.markdown, focusAtStart: false, acceptsEdits: { model.acceptsEdits },
                vim: usesVimMode ? model.vim : nil, onChange: { model.setMarkdown($0) }
            )
            .frame(width: 200, height: 100)
        }
    }

    /// Put a draft's text in a window and give it the keyboard.
    ///
    /// - Parameters:
    ///   - model: The draft.
    ///   - usesVimMode: Whether Vim mode is on.
    ///   - window: The window.
    /// - Returns: The text view.
    private func show(_ model: ComposeModel, usesVimMode: Bool = true, in window: NSWindow) throws -> NSTextView {
        model.vim = VimState(register: VimRegister(clipboard: NSPasteboard.withUniqueName()))
        let host: NSView = NSHostingView(rootView: Text(model: model, usesVimMode: usesVimMode))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        window.contentView?.addSubview(host)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let text: NSTextView = try XCTUnwrap(Self.textView(in: host))
        window.makeFirstResponder(text)
        return text
    }

    /// The first text view, depth first.
    ///
    /// - Parameter view: The root.
    /// - Returns: The view, or `nil`.
    private static func textView(in view: NSView) -> NSTextView? {
        view as? NSTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    /// Press Esc as the application gets it. The window is not on the
    /// screen, so a key its monitor leaves alone is given to the text here.
    ///
    /// - Parameters:
    ///   - window: The window.
    ///   - taken: Whether the window acted on the key.
    private func pressEscape(in window: NSWindow, taken: @escaping @MainActor () -> Bool) throws {
        try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: window)
        guard !taken() else {
            return
        }
        window.firstResponder?.keyDown(
            with: try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false,
                    keyCode: UInt16(kVK_Escape))))
    }

    /// In a quick reply Esc ends typing, then a half-typed command, then closes the box, which keeps its text.
    func testQuickReply() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService(), autosaveDelay: .seconds(3600))
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hello")
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try keys.focusBox()
        let text: NSTextView = try show(quick.compose, in: keys.window)
        let vim: VimState = quick.compose.vim
        XCTAssertTrue(vim.usesEscape)

        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(vim.mode, .normal)
        text.keyDown(with: try Self.event("d"))
        XCTAssertEqual(vim.pendingKeys, "d")
        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(vim.pendingKeys, "")

        text.keyDown(with: try Self.event("v"))
        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(vim.mode, .normal)

        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertFalse(quick.isOpen, "nothing was left to end")
        XCTAssertEqual(quick.userText, "Hello")
    }

    /// Esc held a little too long ends typing and does not close the box as well.
    func testHeldEscape() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService(), autosaveDelay: .seconds(3600))
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try keys.focusBox()
        _ = try show(quick.compose, in: keys.window)
        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertEqual(quick.compose.vim.mode, .normal)
        try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, isARepeat: true, in: keys.window)
        XCTAssertTrue(quick.isOpen)
        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertFalse(quick.isOpen)
    }

    /// With the setting off the first Esc closes the box.
    func testQuickReplyWithoutVimMode() async throws {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService(), autosaveDelay: .seconds(3600))
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try keys.focusBox()
        _ = try show(quick.compose, usesVimMode: false, in: keys.window)
        try pressEscape(in: keys.window) { !quick.isOpen }
        XCTAssertFalse(quick.isOpen)
    }

    /// A compose window never closes on Esc in the text; without Vim mode it does.
    func testComposeWindow() throws {
        for usesVimMode: Bool in [true, false] {
            let service: FakeMailService = FakeMailService()
            service.addAccount(id: 1, email: "me@example.com")
            let model: ComposeModel = ComposeModel(
                draft: ComposeDraft(accountID: 1, markdown: "Hello"), accounts: try service.accounts(), initialFocus: .body,
                service: service, previewDebounce: .zero, autosaveDelay: .seconds(3600))
            let window: NSWindow = KeyPresses.makeWindow()
            let monitor: ComposeKeyMonitor = ComposeKeyMonitor()
            defer {
                monitor.stop()
                window.close()
            }
            var outcomes: [ComposeKeyOutcome] = []
            monitor.window = window
            monitor.start { key in
                outcomes.append(model.handle(key))
                return outcomes.last != .ignored
            }
            let text: NSTextView = try show(model, usesVimMode: usesVimMode, in: window)
            for _ in 0..<3 {
                try pressEscape(in: window) { outcomes.last != .ignored }
            }
            XCTAssertEqual(outcomes, Array(repeating: usesVimMode ? .ignored : .close, count: 3))
            XCTAssertEqual(model.vim.mode, usesVimMode ? .normal : .insert)
            XCTAssertEqual(text.string, "Hello")
        }
    }

    /// The pictures' Vim mode acts only in a snapshot run, and `⎋` is Esc there.
    func testSnapshotHooks() {
        XCTAssertNil(DevSnapshot.vimKeys(environment: [:]))
        XCTAssertEqual(DevSnapshot.vimKeys(environment: ["RIMU_SNAPSHOT_VIM": "on"]), "")
        XCTAssertFalse(DevSnapshot.fillsVimCursor(environment: ["RIMU_SNAPSHOT_VIM": "on"]))
        let run: [String: String] = ["RIMU_SNAPSHOT_VIM": "⎋x", "RIMU_SNAPSHOT_DIR": "/tmp/x"]
        XCTAssertTrue(DevSnapshot.fillsVimCursor(environment: run))
        XCTAssertFalse(DevSnapshot.fillsVimCursor(environment: run.merging(["RIMU_SNAPSHOT_VIM_FOCUS": "0"]) { $1 }))
        XCTAssertEqual(DevSnapshot.keyPresses(from: "⎋x").map(\.keyCode), [UInt16(kVK_Escape), 0])
    }

    /// A letter typed without modifiers.
    ///
    /// - Parameter letter: The letter.
    /// - Returns: The key press.
    private static func event(_ letter: String) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: UInt16(kVK_ANSI_E)))
    }
}
