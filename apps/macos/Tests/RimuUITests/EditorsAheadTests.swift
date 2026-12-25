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
    /// A mail window with its keys, as `KeyCommands` sets it up.
    @MainActor
    private final class KeyWindow {
        /// The window.
        let window: NSWindow = KeyPresses.makeWindow()
        /// Its monitor.
        let monitor: KeyCommandMonitor = KeyCommandMonitor()
        /// Says whose the text is, as the reply box does.
        let marker: EditorMarkerView = EditorMarkerView(editor: UUID())
        /// The text that stands for the reply box's.
        let text: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
        /// The tasks of the commands given.
        private(set) var tasks: [Task<Void, Never>] = []
        /// The app.
        private let model: AppModel

        /// Start reading keys.
        ///
        /// - Parameters:
        ///   - model: The app.
        ///   - messageWindow: The message window it is; `nil` for the main window.
        init(_ model: AppModel, messageWindow: UUID? = nil) {
            self.model = model
            marker.frame = NSRect(x: 0, y: 0, width: 100, height: 50)
            window.contentView?.addSubview(marker)
            marker.addSubview(text)
            monitor.window = window
            monitor.keepKeys(of: model) { messageWindow.map(MailWindow.message) ?? model.mainWindow }
            monitor.isSuspended = {
                messageWindow.map { model.suspendsShortcuts(in: .message($0)) } ?? model.suspendsWindowShortcuts
            }
            monitor.quickReplyOwnsTyping = { model.quickReplyOwnsTyping }
            monitor.quickReplyKey = { model.handleQuickReplyKey($0) }
            monitor.start(
                perform: { [weak self] in self?.tasks.append(model.start($0)) }, leaveSearch: {}, searchKey: { _ in false },
                tabKey: { model.handleTabKey($0) }, threadKey: { _ in false })
        }

        /// Type letters, none of which reaches a text by itself.
        ///
        /// - Parameter letters: The letters.
        func type(_ letters: String) throws {
            for letter in letters {
                try KeyPresses.press(String(letter), keyCode: letter == "#" ? kVK_ANSI_3 : kVK_ANSI_E, in: window)
            }
        }

        /// Whether a chord with Command goes no further than the window's keys.
        ///
        /// - Parameter letter: Its letter.
        /// - Returns: `false` when the menus and the text get it.
        func isTaken(_ letter: String) throws -> Bool {
            let event: NSEvent = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: letter,
                    charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 0))
            return monitor.held.keep(event) ?? false
        }

        /// Give the text the keyboard, as the reply box's of the conversation in front.
        func focusBox() throws {
            marker.editor = try XCTUnwrap(model.activeReader.quickReply).compose.id
            window.makeFirstResponder(text)
        }

        /// Wait for the commands given.
        func finish() async {
            for task in tasks {
                await task.value
            }
        }

        /// Stop.
        func close() {
            monitor.stop()
            window.close()
        }
    }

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
        XCTAssertNil(model.editors.takeNext(for: id), "its window is not in front yet")
        model.compose.windowBecameKey(id)
        XCTAssertEqual(model.editors.takeNext(for: id)?.characters, "x")
        XCTAssertEqual(model.editors.takeNext(for: id)?.characters, "#")
        XCTAssertNil(model.editors.takeNext(for: id))
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        // The box still has the keyboard of its own window.
        XCTAssertFalse(try keys.isTaken("v"))
    }

    /// The same while another compose window has the keyboard, whose own keys
    /// do nothing either; once the new one is in front its keys are its text's.
    func testAnotherComposeWindowGetsNothing() async throws {
        let (_, model) = await CommandOrderFixtures.makeApp()
        /// A compose window's keys, as `ComposeWindow` sets them up.
        func makeWindow(_ id: UUID) -> (NSWindow, ComposeKeyMonitor, NSTextView) {
            let window: NSWindow = KeyPresses.makeWindow()
            let text: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
            window.contentView?.addSubview(text)
            let monitor: ComposeKeyMonitor = ComposeKeyMonitor()
            monitor.window = window
            monitor.held.keepKeys(of: model.editors, in: { .compose(id) })
            monitor.start { key in
                XCTFail("\(key)")
                return true
            }
            return (window, monitor, text)
        }
        await model.start(.compose).value
        let old: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let (window, monitor, text) = makeWindow(old)
        defer {
            monitor.stop()
            window.close()
        }
        model.compose.windowBecameKey(old)
        window.makeFirstResponder(text)
        try await QuickReplyFixtures.waitUntil { !model.editors.areExpected(from: .compose(old)) }

        let composing: Task<Void, Never>? = model.startFromMenu(.compose)
        for (letter, code) in [("h", kVK_ANSI_H), ("\r", kVK_Return), ("i", kVK_ANSI_I)] {
            try KeyPresses.press(letter, keyCode: code, in: window)
        }
        XCTAssertEqual(text.string, "")
        await composing?.value
        let new: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
        let (newWindow, newMonitor, newText) = makeWindow(new)
        defer {
            newMonitor.stop()
            newWindow.close()
        }
        model.compose.windowLostKeyboard(old)
        model.compose.windowBecameKey(new)
        XCTAssertFalse(model.editors.areExpected(from: .compose(old)))
        XCTAssertFalse(model.suspendsWindowShortcuts)
        // Its text has the keyboard later than the window.
        try KeyPresses.press("!", keyCode: kVK_ANSI_1, in: newWindow)
        newWindow.makeFirstResponder(newText)
        try await QuickReplyFixtures.waitUntil { newText.string.hasSuffix("!") }
        XCTAssertEqual(newText.string, "h\ni!")
        XCTAssertEqual(text.string, "")
        // A click in the old one is something else: the keys are its own again.
        model.compose.windowLostKeyboard(new)
        model.compose.windowBecameKey(old)
        model.startFromMenu(.compose)
        XCTAssertTrue(model.editors.areExpected(from: .compose(old)))
        try KeyPresses.click(in: window)
        XCTAssertFalse(model.editors.areExpected(from: .compose(old)))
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
