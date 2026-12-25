import AppKit
import Carbon
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// What is typed early belongs to one opening of an editor: not to another
/// draft that is there instead, nor to the text a draft is moving away from,
/// nor to the same draft opened again.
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

    /// Reply to another message, Reply All and Forward fail while there is a
    /// reply, open or closed: that stays as it is, and gets none of the keys.
    func testAnAnswerThatCannotBeOpenedLeavesTheOtherAlone() async throws {
        let ways: [(String, @MainActor (AppModel) -> Task<Void, Never>)] = [
            ("reply to another", { $0.startReplying(to: 3, in: nil) }),
            ("reply all", { $0.start(.replyAll) }),
            ("forward", { $0.start(.forward) }),
        ]
        for (name, start) in ways {
            for isOpen in [false, true] {
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let (model, quick) = try await makeReply(service, isOpen: isOpen)
                let keys: KeyWindow = KeyWindow(model)
                defer { keys.close() }
                if isOpen {
                    try keys.focusBox()
                }
                service.failReads(of: ["replyDraft", "forwardDraft"], with: RimuError.Invalid(message: "busy"))
                let task: Task<Void, Never> = start(model)
                try keys.type("hi")
                await task.value
                XCTAssertTrue(model.reader.quickReply === quick, name)
                XCTAssertEqual(quick.isOpen, isOpen, name)
                XCTAssertEqual(quick.targetID, 1, name)
                XCTAssertFalse(model.keepsKeys(of: model.mainWindow), name)
                XCTAssertTrue(model.notice != nil || model.errorToast == .forwardNotStarted, name)
                try keys.focusBox()
                try await Task.sleep(for: .milliseconds(20))
                XCTAssertEqual(keys.text.string, "", name)
                XCTAssertEqual(quick.userText, "a", name)
            }
        }
    }

    /// In the app's own window: the reply that could not be opened leaves
    /// the closed one closed, with its text, and the next try gets its keys.
    func testAFailedReplyInTheRealWindow() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let (model, quick) = try await makeReply(service, isOpen: false)
        let window: NSWindow = makeWindow(model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        service.failReads(of: ["replyDraft"], with: RimuError.Invalid(message: "busy"))
        let failing: Task<Void, Never> = model.startReplying(to: 3, in: nil)
        try type("hi", in: window)
        await failing.value
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(quick.userText, "a")
        service.failReads(of: [], with: RimuError.Invalid(message: "busy"))
        let opening: Task<Void, Never> = model.startReplying(to: 3, in: nil)
        try type("yes", in: window)
        await opening.value
        try await QuickReplyFixtures.waitUntil { quick.userText.contains("yes") }
        XCTAssertEqual(quick.targetID, 3)
        XCTAssertFalse(quick.userText.contains("h"))
    }

    /// The conversation's reply is open in a window of its own: that comes
    /// forward, with the keys only when it was asked for as it is. A new
    /// reply to the same message can be to other people than that one.
    func testAReplyInItsOwnWindowGetsOnlyWhatIsMeantForIt() async throws {
        let ways: [(name: String, typed: String, start: (AppModel) -> Task<Void, Never>)] = [
            ("resume", "hi", { model in model.startOpeningEditor { Task { await model.reply(all: false) } } }),
            ("reply all", "", { model in model.startOpeningEditor { Task { await model.reply(all: true) } } }),
            ("reply to its message", "", { $0.startReplying(to: 1, in: nil) }),
            ("reply to another message", "", { $0.startReplying(to: 3, in: nil) }),
        ]
        for way in ways {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let (model, quick) = try await makeReply(service, isOpen: false)
            await model.refreshDrafts()
            let id: UUID = quick.compose.id
            await model.openSavedDraft(try XCTUnwrap(quick.compose.savedDraftID))
            XCTAssertEqual(model.compose.takePendingOpen(), [id])
            model.editors.giveUp()
            let keys: KeyWindow = KeyWindow(model)
            defer { keys.close() }
            let task: Task<Void, Never> = way.start(model)
            try keys.type("h")
            await task.value
            XCTAssertEqual(model.compose.takePendingOpen(), [id], way.name)
            try keys.type("i")
            XCTAssertTrue(model.keepsKeys(of: model.mainWindow), "they do not act on the mail either")
            let own: ComposeKeyWindow = ComposeKeyWindow(model, draft: id)
            defer { own.close() }
            model.compose.windowBecameKey(id)
            own.window.makeFirstResponder(own.text)
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(own.text.string, way.typed, way.name)
            XCTAssertFalse(model.editors.areExpected(from: .compose(id)))
        }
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
