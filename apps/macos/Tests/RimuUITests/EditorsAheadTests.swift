import AppKit
import Carbon
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// A command that opens an editor has the keys from then on: until the
/// editor has the keyboard they act on no mail, and what they type is typed
/// into it. All keys here are real events through the window's monitor.
@MainActor
final class EditorsAheadTests: XCTestCase {
    /// Send a reply from the box of the conversation in front and take it back.
    ///
    /// - Parameter model: The app.
    private func undoReply(in model: AppModel) async throws {
        await model.openQuickReply(.reply)
        let editor: ComposeModel = try XCTUnwrap(model.activeReader.quickReply?.compose)
        editor.setAddresses(.to, "anna@example.com")
        _ = await editor.send()
        await model.queuedRefreshTask?.value
        await model.start(.undo).value
        XCTAssertEqual(model.activeReader.quickReply?.isOpen, true)
    }

    /// Undo of a reply opens its box: Delete and the other keys pressed
    /// before that has the keyboard take no mail, and are typed into it.
    func testWhatUndoOpensInTheBoxHasTheKeys() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try await undoReply(in: model)
        XCTAssertTrue(model.suspendsWindowShortcuts)
        try keys.type("#e")
        await keys.finish()
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        XCTAssertEqual(model.activeReader.quickReply?.isOpen, true)
        XCTAssertFalse(model.menuEnables(.archive))
        try keys.focusBox()
        try await QuickReplyFixtures.waitUntil { !keys.text.string.isEmpty }
        XCTAssertEqual(keys.text.string, "#e")
        XCTAssertFalse(model.suspendsWindowShortcuts)
        // The box is left: the keys are the list's again.
        keys.window.makeFirstResponder(nil)
        try keys.type("#")
        await keys.finish()
        XCTAssertEqual(service.ids(in: 10), [8, 9])
    }

    /// Every command that writes something has the keys from its own press,
    /// however fast the next come; they are typed before the first key
    /// pressed once the text has the keyboard.
    func testTheKeysRightAfterACommandAreTyped() async throws {
        for (key, code) in [("r", kVK_ANSI_R), ("a", kVK_ANSI_A), ("f", kVK_ANSI_F)] {
            let (service, model) = await CommandOrderFixtures.makeApp()
            let keys: KeyWindow = KeyWindow(model)
            defer { keys.close() }
            try KeyPresses.press(key, keyCode: code, in: keys.window)
            // The key is still down: its repeats type nothing.
            try KeyPresses.press(key, keyCode: code, isARepeat: true, in: keys.window)
            try keys.type("#e")
            await keys.finish()
            try keys.type("j")
            XCTAssertEqual(model.reader.quickReply?.isOpen, true, key)
            try keys.focusBox()
            // This one is the text's, which only the key window gets from the application.
            try keys.type("e")
            XCTAssertEqual(keys.text.string, "#ej", key)
            XCTAssertEqual(service.ids(in: 10), [7, 8, 9], key)
            XCTAssertEqual(model.list.selectedID, 7, key)
        }
    }

    /// The same for a compose window, whose text gets the keyboard after the window does.
    func testAComposeWindowGetsWhatWasTyped() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try KeyPresses.press("c", keyCode: kVK_ANSI_C, in: keys.window)
        try keys.type("#a")
        await keys.finish()
        try keys.type("e")
        let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let window: NSWindow = KeyPresses.makeWindow()
        defer { window.close() }
        let text: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
        window.contentView?.addSubview(text)
        let delivery: HeldKeyDelivery = HeldKeyDelivery()
        delivery.window = window
        delivery.keepKeys(of: model.editors, in: { .compose(id) })
        model.compose.windowBecameKey(id)
        XCTAssertFalse(model.suspendsWindowShortcuts)
        XCTAssertEqual(text.string, "")
        window.makeFirstResponder(text)
        try await QuickReplyFixtures.waitUntil { !text.string.isEmpty }
        XCTAssertEqual(text.string, "#ae")
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// The app's own main window and reply box: `r` and a word typed at once,
    /// and again after the reply was sent and taken back.
    func testTheRealReplyBox() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.contentView = NSHostingView(rootView: MainWindow(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        window.makeFirstResponder(nil)
        try KeyPresses.press("r", keyCode: kVK_ANSI_R, in: window)
        for (letter, code) in [("h", kVK_ANSI_H), ("e", kVK_ANSI_E), ("#", kVK_ANSI_3), ("j", kVK_ANSI_J)] {
            try KeyPresses.press(letter, keyCode: code, in: window)
        }
        try await QuickReplyFixtures.waitUntil { model.reader.quickReply?.userText.contains("he#j") ?? false }
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(quick.userText.trimmingCharacters(in: .whitespacesAndNewlines), "he#j")
        XCTAssertTrue(window.firstResponder is NSTextView)
        XCTAssertFalse(model.suspendsWindowShortcuts)

        quick.compose.setAddresses(.to, "anna@example.com")
        _ = await quick.compose.send()
        await model.queuedRefreshTask?.value
        try await QuickReplyFixtures.waitUntil { !(window.firstResponder is NSTextView) }
        let undoing: Task<Void, Never> = model.start(.undo)
        try KeyPresses.press("#", keyCode: kVK_ANSI_3, in: window)
        await undoing.value
        // The box opens with the cursor before its text.
        try await QuickReplyFixtures.waitUntil { model.reader.quickReply?.userText.hasPrefix("#he#j") ?? false }
        XCTAssertEqual(model.reader.quickReply?.isOpen, true)
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        XCTAssertEqual(model.list.selectedID, 7)
    }

    /// The app's own compose window: what is typed right after `c` is in its To field.
    func testTheRealComposeWindow() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try KeyPresses.press("c", keyCode: kVK_ANSI_C, in: keys.window)
        try keys.type("ae")
        await keys.finish()
        let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models[id])
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 800, height: 600))
        window.contentView = NSHostingView(rootView: ComposeWindow(model: draft, center: model.compose))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        // No window of a test is the key window: this says so in its place.
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await QuickReplyFixtures.waitUntil { (window.firstResponder as? NSTextView)?.string == "ae" }
        XCTAssertFalse(model.suspendsWindowShortcuts)
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// macOS gives a new compose window the keyboard before its content is
    /// there to hear of it. What was typed until then is in its To field,
    /// and the next keys are its own.
    func testAComposeWindowThatHasTheKeyboardFromTheStart() async throws {
        for (usesVimMode, isZen) in [(false, false), (true, false), (false, true), (true, true)] {
            let name: String = "Vim mode \(usesVimMode), Zen \(isZen)"
            let (service, model) = await CommandOrderFixtures.makeApp()
            let keys: KeyWindow = KeyWindow(model)
            defer { keys.close() }
            try KeyPresses.press("c", keyCode: kVK_ANSI_C, in: keys.window)
            try keys.type("ae")
            await keys.finish()
            let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
            let draft: ComposeModel = try XCTUnwrap(model.compose.models[id])
            if isZen {
                _ = draft.handle(.toggleZen)
            }
            let window: WindowWithTheKeyboard = WindowWithTheKeyboard(
                contentRect: NSRect(x: -3000, y: -3000, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            withObservationTracking {
                _ = model.compose.keyboardID
            } onChange: {
                // The application hands keys to its real key window only, so the text gets them from the window itself.
                MainActor.assumeIsolated { window.hasTheKeyboard = false }
            }
            window.contentView = NSHostingView(
                rootView: ComposeWindow(model: draft, center: model.compose, usesVimMode: usesVimMode))
            window.contentView?.layoutSubtreeIfNeeded()
            defer { window.close() }
            try await QuickReplyFixtures.waitUntil { (window.firstResponder as? NSTextView)?.string == "ae" }
            XCTAssertEqual((window.firstResponder as? NSTextView)?.string, "ae", name)
            XCTAssertEqual(model.compose.keyboardID, id, name)
            XCTAssertFalse(model.editors.areExpected(from: .compose(id)), "\(name): the next keys are the window's own")
            XCTAssertEqual(service.ids(in: 10), [7, 8, 9], name)
        }
    }

    /// A forward that opens in Zen: what follows the Tab after the address is
    /// typed into the text, and the keyboard stays there.
    func testARealForwardInZen() async throws {
        let (_, model) = await CommandOrderFixtures.makeApp()
        model.general.replyEditor = .zen
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        try KeyPresses.press("f", keyCode: kVK_ANSI_F, in: keys.window)
        try keys.type("anna@example.com")
        try KeyPresses.press("\t", keyCode: kVK_Tab, in: keys.window)
        try keys.type("Hi")
        await keys.finish()
        let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models[id])
        XCTAssertTrue(draft.isZen)
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 800, height: 600))
        window.contentView = NSHostingView(rootView: ComposeWindow(model: draft, center: model.compose))
        defer { window.close() }
        // The moment the window is there, as macOS does.
        DispatchQueue.main.async { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
        window.contentView?.layoutSubtreeIfNeeded()
        try await QuickReplyFixtures.waitUntil { draft.draft.markdown.hasPrefix("Hi") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.firstResponder is MarkdownEditor.MarkdownTextView)
        XCTAssertEqual(draft.recipientCount, 1)
    }

    /// The keys are for the new compose window while the reply box still has
    /// the keyboard: it gets none of them, nor what is pasted.
    func testAnotherBoxWithTheKeyboardGetsNothing() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        await model.openQuickReply(.reply)
        try keys.focusBox()
        try await QuickReplyFixtures.waitUntil { !model.suspendsWindowShortcuts }
        let composing: Task<Void, Never>? = model.startFromMenu(.compose)
        try keys.type("x")
        await composing?.value
        try keys.type("#")
        XCTAssertEqual(keys.text.string, "")
        XCTAssertTrue(try keys.isTaken("v"), "Paste")
        XCTAssertFalse(try keys.isTaken("n"), "New Message goes on to the menu")
        let id: UUID = try XCTUnwrap(model.compose.pendingOpen.first)
        XCTAssertNil(model.editors.takeNext(for: id, in: .compose(id)), "its window is not in front yet")
        model.compose.windowBecameKey(id)
        XCTAssertEqual(model.editors.takeNext(for: id, in: .compose(id))?.characters, "x")
        XCTAssertEqual(model.editors.takeNext(for: id, in: .compose(id))?.characters, "#")
        XCTAssertNil(model.editors.takeNext(for: id, in: .compose(id)))
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        // The box still has the keyboard of its own window.
        XCTAssertFalse(try keys.isTaken("v"))
    }

    /// The same while another compose window has the keyboard, whose own keys
    /// do nothing either; once the new one is in front its keys are its text's.
    func testAnotherComposeWindowGetsNothing() async throws {
        let (_, model) = await CommandOrderFixtures.makeApp()
        await model.start(.compose).value
        let old: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let before: ComposeKeyWindow = ComposeKeyWindow(model, draft: old) { key in
            XCTFail("\(key)")
            return true
        }
        defer { before.close() }
        model.compose.windowBecameKey(old)
        before.window.makeFirstResponder(before.text)
        try await QuickReplyFixtures.waitUntil { !model.editors.areExpected(from: .compose(old)) }

        let composing: Task<Void, Never>? = model.startFromMenu(.compose)
        for (letter, code) in [("h", kVK_ANSI_H), ("\r", kVK_Return), ("i", kVK_ANSI_I)] {
            try KeyPresses.press(letter, keyCode: code, in: before.window)
        }
        XCTAssertEqual(before.text.string, "")
        await composing?.value
        let new: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let next: ComposeKeyWindow = ComposeKeyWindow(model, draft: new)
        defer { next.close() }
        model.compose.windowLostKeyboard(old)
        model.compose.windowBecameKey(new)
        XCTAssertFalse(model.editors.areExpected(from: .compose(old)))
        XCTAssertFalse(model.suspendsWindowShortcuts)
        // Its text has the keyboard later than the window.
        try KeyPresses.press("!", keyCode: kVK_ANSI_1, in: next.window)
        next.window.makeFirstResponder(next.text)
        try await QuickReplyFixtures.waitUntil { next.text.string.hasSuffix("!") }
        XCTAssertEqual(next.text.string, "h\ni!")
        XCTAssertEqual(before.text.string, "")
        // A click in the old one is something else: the keys are its own again.
        model.compose.windowLostKeyboard(new)
        model.compose.windowBecameKey(old)
        model.startFromMenu(.compose)
        XCTAssertTrue(model.editors.areExpected(from: .compose(old)))
        try KeyPresses.click(in: before.window)
        XCTAssertFalse(model.editors.areExpected(from: .compose(old)))
    }

    /// An input method composes in the reply box when New Message is chosen:
    /// Return, Tab and Esc finish or cancel that there. What is pressed after
    /// it waits for the new window.
    func testAnInputMethodFinishesFirst() async throws {
        for (character, code) in [("\r", kVK_Return), ("\t", kVK_Tab), ("\u{1B}", kVK_Escape)] {
            let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
            let keys: KeyWindow = KeyWindow(model)
            defer { keys.close() }
            await model.start(.reply).value
            try keys.focusBox()
            try await QuickReplyFixtures.waitUntil { !model.suspendsWindowShortcuts }
            keys.text.setMarkedText(
                "ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            await model.start(.compose).value
            XCTAssertTrue(model.keepsKeys(of: model.mainWindow))
            try KeyPresses.press(character, keyCode: code, in: keys.window)
            XCTAssertTrue(model.keepsKeys(of: model.mainWindow), "Esc is the input method's")
            keys.text.unmarkText()
            try keys.type("x")
            let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
            let own: ComposeKeyWindow = ComposeKeyWindow(model, draft: id)
            defer { own.close() }
            model.compose.windowBecameKey(id)
            own.window.makeFirstResponder(own.text)
            try await QuickReplyFixtures.waitUntil { !own.text.string.isEmpty }
            XCTAssertEqual(own.text.string, "x", "\(code)")
        }
    }

    /// In the app's own window: a reply is opened in one tab while the text of
    /// the reply in another one still has the keyboard. That one gets nothing.
    func testTheTextOfTheTabBeforeGetsNothing() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.contentView = NSHostingView(rootView: MainWindow(model: model))
        defer { window.close() }
        await model.openInNewTab(8)
        await model.openQuickReply(.reply)
        let other: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply)
        try await QuickReplyFixtures.waitUntil { window.firstResponder is NSTextView && !model.suspendsWindowShortcuts }
        try KeyPresses.press("o", keyCode: kVK_ANSI_O, in: window)
        model.tabs.selectMailbox()
        let task: Task<Void, Never> = model.start(.reply)
        // The view of the other tab is still there, and has the keyboard.
        XCTAssertTrue(window.firstResponder is NSTextView)
        try KeyPresses.press("h", keyCode: kVK_ANSI_H, in: window)
        try KeyPresses.press("i", keyCode: kVK_ANSI_I, in: window)
        await task.value
        try await QuickReplyFixtures.waitUntil { model.reader.quickReply?.userText.contains("hi") ?? false }
        XCTAssertFalse(other.userText.contains("h"), other.userText)
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// In the app's own window: what is typed after Undo Send goes into the
    /// reply that comes back, whose tab is shown again, and not into the one
    /// to somebody else that is open in front.
    func testUndoSendInAnotherTabTypesIntoTheReplyItRestores() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.contentView = NSHostingView(rootView: MainWindow(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        await model.openQuickReply(.reply)
        let first: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        first.compose.setAddresses(.to, "ann@example.com")
        first.setUserText("a")
        _ = await first.compose.send()
        await model.queuedRefreshTask?.value
        await model.openInNewTab(8)
        await model.openQuickReply(.reply)
        let other: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply)
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try KeyPresses.press("h", keyCode: kVK_ANSI_H, in: window)
        try KeyPresses.press("i", keyCode: kVK_ANSI_I, in: window)
        await undoing.value
        try await QuickReplyFixtures.waitUntil { first.userText.contains("hi") }
        XCTAssertNil(model.tabs.active)
        XCTAssertFalse(other.userText.contains("h"), other.userText)
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// A click takes the keys back, also when the editor opens only after it, and what was typed is gone.
    func testAClickHasTheKeys() async throws {
        for button in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            for isBefore in [true, false] {
                let (service, model) = await CommandOrderFixtures.makeApp()
                let keys: KeyWindow = KeyWindow(model)
                defer { keys.close() }
                try KeyPresses.press("r", keyCode: kVK_ANSI_R, in: keys.window)
                try keys.type("x")
                if !isBefore {
                    await keys.finish()
                }
                XCTAssertTrue(model.suspendsWindowShortcuts)
                try KeyPresses.click(button, in: keys.window)
                await keys.finish()
                XCTAssertFalse(model.suspendsWindowShortcuts, "before: \(isBefore)")
                try keys.type("#")
                await keys.finish()
                XCTAssertEqual(service.ids(in: 10), [8, 9], "before: \(isBefore)")
                keys.window.makeFirstResponder(keys.text)
                try await Task.sleep(for: .milliseconds(20))
                XCTAssertEqual(keys.text.string, "")
            }
        }
    }

    /// However long the core or the system takes, no key acts on the mail,
    /// and the text gets all of them.
    func testTheKeysWaitAsLongAsItTakes() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        service.callHold.holdNext()
        try KeyPresses.press("r", keyCode: kVK_ANSI_R, in: keys.window)
        try keys.type("h")
        try await Task.sleep(for: .milliseconds(2200))
        try keys.type("#")
        service.callHold.cancel()
        await keys.finish()
        XCTAssertEqual(model.reader.quickReply?.isOpen, true)
        try keys.type("e")
        try await Task.sleep(for: .milliseconds(2200))
        try keys.type("#")
        await keys.finish()
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        try keys.focusBox()
        try await QuickReplyFixtures.waitUntil { keys.text.string == "h#e#" }
        XCTAssertFalse(model.suspendsWindowShortcuts)
    }

    /// Esc gives the keys back, before and after the editor is there, and does nothing else.
    func testEscGivesTheKeysBack() async throws {
        for isBefore in [true, false] {
            let (service, model) = await CommandOrderFixtures.makeApp()
            let keys: KeyWindow = KeyWindow(model)
            defer { keys.close() }
            service.callHold.holdNext()
            try KeyPresses.press("r", keyCode: kVK_ANSI_R, in: keys.window)
            try keys.type("x")
            if !isBefore {
                service.callHold.cancel()
                await keys.finish()
            }
            XCTAssertTrue(model.suspendsWindowShortcuts)
            try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: keys.window)
            XCTAssertFalse(model.suspendsWindowShortcuts, "before: \(isBefore)")
            XCTAssertEqual(model.list.selectedID, 7)
            service.callHold.cancel()
            await keys.finish()
            XCTAssertFalse(model.suspendsWindowShortcuts, "before: \(isBefore)")
            try keys.focusBox()
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(keys.text.string, "")
        }
    }

    /// An editor that is closed before it had the keyboard gives the keys back too.
    func testClosingTheEditorGivesTheKeysBack() async throws {
        let (_, model) = await CommandOrderFixtures.makeApp()
        await model.start(.reply).value
        XCTAssertTrue(model.suspendsWindowShortcuts)
        model.closeQuickReply()
        XCTAssertFalse(model.suspendsWindowShortcuts)
        try XCTUnwrap(model.reader.quickReply).open()
        XCTAssertFalse(model.suspendsWindowShortcuts, "opened again it is not the one waited for")

        await model.start(.compose).value
        XCTAssertTrue(model.suspendsWindowShortcuts)
        let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let closing: Task<Void, Never> = model.compose.beginClosingWindow(try XCTUnwrap(model.compose.model(for: id)))
        XCTAssertFalse(model.suspendsWindowShortcuts, "at once, not when it is saved")
        await closing.value

        await model.openInWindow(8)
        let window: UUID = try XCTUnwrap(model.messageWindows.windows.first).id
        model.messageWindows.focus(window)
        await model.start(.reply).value
        XCTAssertTrue(model.suspendsShortcuts(in: .message(window)))
        model.leaveQuestions(of: .message(window))
        XCTAssertFalse(model.suspendsShortcuts(in: .message(window)))
    }

    /// A reply to the open row while several are selected: the reading pane
    /// shows its box, which would never have the keyboard behind the selection.
    func testAReplyEndsTheSelectionThatHidesIt() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.start(.extendSelectionDown).value
        XCTAssertTrue(model.showsBulkView)
        await model.start(.reply).value
        XCTAssertFalse(model.showsBulkView)
        XCTAssertEqual(model.list.selectedID, 7, "the conversation answered")
        XCTAssertTrue(model.suspendsWindowShortcuts)
        await model.start(.trash).value
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// Every box of the app gives its text the keyboard when it opens, a
    /// forward's its address input while it has no recipient: the keys wait for that.
    func testEveryRealBoxTakesTheKeyboard() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.contentView = NSHostingView(rootView: MainWindow(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        /// Type after a command, and wait for the keys to be somewhere.
        func type(_ letters: String, after command: MailCommand, _ name: String) async throws {
            window.makeFirstResponder(nil)
            let task: Task<Void, Never> = model.start(command)
            for letter in letters {
                try KeyPresses.press(String(letter), keyCode: letter == "\t" ? kVK_Tab : kVK_ANSI_E, in: window)
            }
            await task.value
            try await QuickReplyFixtures.waitUntil { !model.suspendsWindowShortcuts }
            XCTAssertTrue(window.firstResponder is NSTextView, name)
        }
        try await type("anna@example.com\tHello", after: .forward, "a new forward")
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.userText.contains("Hello"), "what follows a Tab is typed where that leads: \(quick.userText)")
        // A window of a test is never the key window: its Tab does not go through the box's own keys.
        quick.compose.setAddresses(.to, "anna@example.com, ")
        model.closeQuickReply()
        try await type("2", after: .reply, "a closed forward with a recipient")
        XCTAssertTrue(quick.userText.contains("2"), quick.userText)
        _ = await quick.compose.send()
        await model.queuedRefreshTask?.value
        try await type("3", after: .undo, "a forward taken back")
        XCTAssertTrue(quick.userText.contains("3"), quick.userText)
        try await type("4", after: .replyAll, "another mode")
        XCTAssertTrue(quick.userText.contains("4"), quick.userText)
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// A command that opens nothing leaves the keys to the window.
    func testACommandThatOpensNothing() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.start(.goToInbox).value
        XCTAssertNil(model.list.selectedID)
        await model.start(.reply).value
        XCTAssertFalse(model.suspendsWindowShortcuts)
        await model.open(8)
        await model.start(.trash).value
        XCTAssertEqual(service.ids(in: 10), [7, 9])
    }

    /// The window's tab keys and the menus' key equivalents do not reach past the editor either.
    func testChordsActOnNothing() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.openInNewTab(8)
        let keys: KeyWindow = KeyWindow(model)
        defer { keys.close() }
        await model.start(.reply).value
        try KeyPresses.press("w", keyCode: kVK_ANSI_W, modifiers: .command, in: keys.window)
        try KeyPresses.press("1", keyCode: kVK_ANSI_1, modifiers: .command, in: keys.window)
        XCTAssertEqual(model.tabs.tabs.count, 1)
        XCTAssertNotNil(model.tabs.active)
        for command in MailCommand.allCases where !AppModel.needsNoMail(command) {
            XCTAssertFalse(model.menuEnables(command), "\(command)")
            let task: Task<Void, Never>? = model.startFromMenu(command)
            XCTAssertNil(task, "\(command)")
        }
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        try keys.focusBox()
        XCTAssertEqual(keys.text.string, "", "a chord types nothing")
    }

    /// A box has the keys of its own window, a compose window those of every window.
    func testTwoWindows() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.openInWindow(8)
        let window: UUID = try XCTUnwrap(model.messageWindows.windows.first).id
        let main: KeyWindow = KeyWindow(model)
        let other: KeyWindow = KeyWindow(model, messageWindow: window)
        defer {
            main.close()
            other.close()
        }
        model.messageWindows.focus(window)
        await model.start(.reply).value
        XCTAssertTrue(model.suspendsShortcuts(in: .message(window)))
        XCTAssertFalse(model.suspendsWindowShortcuts)
        try other.type("#")
        await other.finish()
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        model.messageWindows.blur(window)
        try main.type("#")
        await main.finish()
        XCTAssertEqual(service.ids(in: 10), [8, 9])
        model.messageWindows.focus(window)
        try other.focusBox()
        try await QuickReplyFixtures.waitUntil { !other.text.string.isEmpty }
        XCTAssertEqual(other.text.string, "#")

        model.messageWindows.blur(window)
        await model.start(.compose).value
        XCTAssertTrue(model.suspendsWindowShortcuts)
        XCTAssertTrue(model.suspendsShortcuts(in: .message(window)))
    }

    /// Every other way to open an editor has the keys too, until its window has the keyboard.
    func testEveryOpener() async throws {
        let openers: [(String, (AppModel, FakeMailService) async throws -> Void)] = [
            ("Edit in the Outbox", { model, _ in await model.startStatusLink(.edit, for: 60).value }),
            ("a link's Undo", { model, _ in await model.startOutgoingLink(.undo, for: 60).value }),
            ("a mailto link", { model, _ in
                model.compose(mailto: MailtoLink(to: ["anna@example.com"], cc: [], bcc: [], subject: "Hi", body: ""))
            }),
            ("a saved draft", { model, service in
                let taken: TakenBack? = try service.outgoingToDraft(outboxId: 60)
                await model.openSavedDraft(try XCTUnwrap(taken).draftId)
            }),
            ("the full editor", { model, _ in
                await model.openQuickReply(.reply)
                model.openQuickReplyInFullEditor()
            }),
        ]
        for (name, open) in openers {
            let (service, model) = await CommandOrderFixtures.makeApp()
            service.addOutboxEntry(id: 60, accountID: 1, subject: "Waiting", to: [])
            await model.outbox.refresh()
            try await open(model, service)
            XCTAssertTrue(model.suspendsWindowShortcuts, name)
            await model.start(.trash).value
            XCTAssertEqual(service.ids(in: 10), [7, 8, 9], name)
            let window: UUID = try XCTUnwrap(model.compose.pendingOpen.last, name)
            model.compose.windowBecameKey(window)
            XCTAssertFalse(model.suspendsWindowShortcuts, name)
        }
    }

    /// A template chosen in the palette for the open reply box: the box has the keyboard next.
    func testATemplateGoesOnInTheBox() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        let requests: Int = quick.bodyFocusRequests
        let template: TemplateInfo = TemplateInfo(id: 5, name: "Thanks", subject: "", markdown: "Thanks", files: [])
        model.palette.open(entries: AppModel.templateEntries([template]), context: nil)
        await model.startPaletteEntry(try XCTUnwrap(AppModel.templateEntries([template]).first)).value
        XCTAssertFalse(model.palette.isOpen)
        XCTAssertEqual(quick.bodyFocusRequests, requests + 1)
        XCTAssertTrue(model.suspendsWindowShortcuts)
        await model.start(.trash).value
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// A question over the window has its keys; none is kept for an editor behind it.
    func testAQuestionInFrontKeepsNothing() async throws {
        let (_, model) = await CommandOrderFixtures.makeApp()
        await model.start(.reply).value
        XCTAssertTrue(model.keepsKeys(of: model.mainWindow))
        await model.askToEmptyTrash(.smart(.trash))
        XCTAssertFalse(model.keepsKeys(of: model.mainWindow))
        XCTAssertTrue(model.suspendsWindowShortcuts)
    }
}

/// A window that says it is the key window, which no window of a test gets to be.
private final class WindowWithTheKeyboard: NSWindow {
    /// Whether it says so.
    var hasTheKeyboard: Bool = true
    /// What it says.
    override var isKeyWindow: Bool { hasTheKeyboard }
}
