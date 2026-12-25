import AppKit
import Carbon
import RimuCore
import XCTest

@testable import RimuUI

/// Every way to open an editor, whatever has the keyboard before, whenever
/// its work ends and the editor gets the keyboard, and whatever the user does
/// meanwhile: no key acts on the mail, and all that was typed is in that
/// editor's text, or nowhere.
@MainActor
final class EditorsAheadTableTests: XCTestCase {
    /// What has the keyboard when the editor is asked for.
    private enum Before: CaseIterable {
        /// The list.
        case list
        /// The text of another conversation's reply, which is not gone yet.
        case otherBox
        /// The search field.
        case search
        /// Another compose window.
        case compose
    }

    /// When the work that opens the editor ends.
    private enum Ending: CaseIterable {
        /// Nothing holds it up.
        case atOnce
        /// After more keys.
        case late
        /// Not while the test looks.
        case never
        /// The core refuses.
        case fails
    }

    /// When the editor's text has the keyboard.
    private enum Focus: CaseIterable {
        /// As soon as it is there.
        case before
        /// After more keys.
        case late
        /// Never.
        case never
    }

    /// What the user does while the editor is to come.
    private enum Meanwhile: CaseIterable {
        /// Only types.
        case nothing
        /// Clicks.
        case click
        /// Chooses another tab.
        case otherTab
        /// Presses Esc.
        case escape
        /// Closes the window it was asked for in.
        case closeWindow
    }

    /// One combination.
    private struct Case {
        /// How the editor is opened.
        let opener: EditorOpenersTests.Opener
        /// What has the keyboard first.
        let before: Before
        /// When its work ends.
        let ending: Ending
        /// When it has the keyboard.
        let focus: Focus
        /// What the user does.
        let meanwhile: Meanwhile

        /// Whether it can happen: with a compose window in front only its
        /// menu bar and links open an editor, and what reads nothing neither
        /// fails nor lasts. Once the user has turned away, when the text gets the keyboard makes no difference.
        var isPossible: Bool {
            if before == .compose, opener != .compose, opener != .mailto {
                return false
            }
            if meanwhile != .nothing, focus != .before {
                return false
            }
            switch ending {
            case .atOnce:
                return true
            case .late:
                return opener.call != nil
            case .never, .fails:
                return opener.call != nil && focus == .before
            }
        }
    }

    /// The editor that was opened, last of all.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - windows: The compose windows asked for before.
    /// - Returns: Its draft, and whether it is in a compose window; `nil` when none is open.
    private func opened(in model: AppModel, besides windows: Set<UUID>) -> (id: UUID, isWindow: Bool)? {
        if let window = model.compose.pendingOpen.last(where: { !windows.contains($0) }) {
            return (window, true)
        }
        return model.reader.quickReply.flatMap { $0.isOpen ? ($0.compose.id, false) : nil }
    }

    /// Go through one combination.
    ///
    /// - Parameter one: The combination.
    private func check(_ one: Case) async throws {
        let name: String = "\(one)"
        let (service, model, draft) = try await EditorOpenersTests.makeApp(for: one.opener)
        let main: KeyWindow = KeyWindow(model)
        defer { main.close() }
        let other: NSTextView = NSTextView(frame: NSRect(x: 0, y: 60, width: 100, height: 20))
        main.window.contentView?.addSubview(other)
        var composing: ComposeKeyWindow?
        defer { composing?.close() }
        let tab: MailTab = MailTab(
            row: try XCTUnwrap(model.list.rows.first { $0.id == 8 } ?? service.message(8)), service: service)
        model.tabs.append(tab, inFront: false)
        switch one.before {
        case .list:
            break
        case .otherBox:
            // The mark says whose it is.
            main.window.makeFirstResponder(main.text)
        case .search:
            main.window.makeFirstResponder(other)
        case .compose:
            await model.start(.compose).value
            let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first)
            let window: ComposeKeyWindow = ComposeKeyWindow(model, draft: id)
            composing = window
            model.compose.windowBecameKey(id)
            window.window.makeFirstResponder(window.text)
            try await QuickReplyFixtures.waitUntil { !model.editors.areExpected(from: .compose(id)) }
        }
        let windows: Set<UUID> = Set(model.compose.pendingOpen)
        let inbox: [UInt64] = service.ids(in: 10)
        let front: NSWindow = composing?.window ?? main.window
        /// Type in the window in front.
        func type(_ letters: String) throws {
            for letter in letters {
                try KeyPresses.press(String(letter), keyCode: letter == "#" ? kVK_ANSI_3 : kVK_ANSI_E, in: front)
            }
        }

        switch one.ending {
        case .atOnce:
            break
        case .late, .never:
            service.callHold.holdNext()
        case .fails:
            service.failReads(of: Set([one.opener.call].compactMap { $0 }), with: RimuError.Invalid(message: "refused"))
        }
        let task: Task<Void, Never> = EditorOpenersTests.start(one.opener, in: model, draft: draft)
        try type("#e")
        var typed: String = "#e"
        if one.ending == .late || one.ending == .never {
            try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
            try type("#")
            typed += "#"
        }
        switch one.meanwhile {
        case .nothing:
            break
        case .click:
            try KeyPresses.click(in: front)
        case .otherTab:
            model.tabs.activate(tab)
        case .escape:
            try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: front)
        case .closeWindow:
            model.leaveQuestions(of: model.mainWindow)
        }
        if one.ending == .never {
            XCTAssertEqual(model.keepsKeys(of: model.mainWindow), one.meanwhile == .nothing, name)
            XCTAssertEqual(service.ids(in: 10), inbox, name)
        }
        service.callHold.cancel()
        await task.value
        if let editor = opened(in: model, besides: windows) {
            if one.focus == .late, one.meanwhile == .nothing {
                try type("e#")
                typed += "e#"
            }
            let text: NSTextView
            var window: ComposeKeyWindow?
            defer { window?.close() }
            if editor.isWindow {
                let opened: ComposeKeyWindow = ComposeKeyWindow(model, draft: editor.id)
                window = opened
                text = opened.text
            } else {
                text = main.text
            }
            if one.focus == .never {
                try await Task.sleep(for: .milliseconds(1))
                let isKept: Bool = model.keepsKeys(of: model.mainWindow) || !model.isOpen(model.mainWindow)
                XCTAssertTrue(one.meanwhile != .nothing || isKept, name)
            } else {
                if let window {
                    model.compose.windowBecameKey(editor.id)
                    window.window.makeFirstResponder(text)
                } else {
                    main.window.makeFirstResponder(nil)
                    main.marker.editor = editor.id
                    main.window.makeFirstResponder(text)
                }
                // Delivered on the next turn of the run loop.
                try await Task.sleep(for: .milliseconds(3))
                switch one.meanwhile {
                case .nothing:
                    XCTAssertEqual(text.string, one.ending == .fails ? "" : typed, name)
                    XCTAssertFalse(model.keepsKeys(of: model.mainWindow), name)
                case .click, .otherTab, .escape:
                    XCTAssertEqual(text.string, "", name)
                case .closeWindow:
                    // A compose window that was open by then is still there, and has them.
                    XCTAssertTrue(["", typed].contains(text.string), name)
                }
            }
            if editor.isWindow {
                XCTAssertEqual(main.text.string, "", name)
            }
        } else {
            // Another tab chosen before the work began: its conversation is not on screen any more.
            XCTAssertTrue(one.ending == .fails || one.meanwhile == .otherTab, "nothing opened: \(name)")
            XCTAssertFalse(model.keepsKeys(of: model.mainWindow), name)
            XCTAssertEqual(main.text.string, "", name)
        }
        XCTAssertEqual(other.string, "", name)
        XCTAssertEqual(composing?.text.string ?? "", "", name)
        await main.finish()
        XCTAssertEqual(service.ids(in: 10), inbox, name)
        XCTAssertEqual(service.ids(in: 12), [31, 32], name)
    }

    /// All of them.
    func testNoKeyActsOnMailAndNoneGoesAstray() async throws {
        var count: Int = 0
        for opener in EditorOpenersTests.Opener.allCases {
            for before in Before.allCases {
                for ending in Ending.allCases {
                    for focus in Focus.allCases {
                        for meanwhile in Meanwhile.allCases {
                            let one: Case = Case(
                                opener: opener, before: before, ending: ending, focus: focus, meanwhile: meanwhile)
                            if one.isPossible {
                                count += 1
                                try await check(one)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(count, 1200)
    }

    /// A reply that Undo brings back in another tab or window than the one in
    /// front comes in front with the keys typed for it; once something else
    /// was chosen it waits where it is, and what was typed goes nowhere.
    func testUndoBringsTheReplyInFront() async throws {
        for restored in Side.allCases {
            for pressed in Side.allCases {
                for meanwhile in [Meanwhile.nothing, .click, .otherTab, .escape] {
                    for isDiscard in [false, true] {
                        try await checkUndo(of: restored, from: pressed, meanwhile, isDiscard: isDiscard)
                    }
                }
            }
        }
    }

    /// Where a conversation is.
    private enum Side: CaseIterable {
        /// The reading pane, beside the list.
        case pane
        /// A tab.
        case tab
        /// A message window.
        case window
    }

    /// Undo a reply of one place in another, whose own reply is open.
    ///
    /// - Parameters:
    ///   - restored: Where the reply that is taken back was written.
    ///   - pressed: Where Undo is given.
    ///   - meanwhile: What the user does before it is there.
    ///   - isDiscard: Whether it was discarded, not sent.
    private func checkUndo(of restored: Side, from pressed: Side, _ meanwhile: Meanwhile, isDiscard: Bool) async throws {
        let name: String = "\(restored) from \(pressed), \(meanwhile), discarded: \(isDiscard)"
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.openInNewTab(8)
        await model.openInWindow(9)
        await model.openInNewTab(9)
        let tab: MailTab = try XCTUnwrap(model.tabs.tabs.first)
        let another: MailTab = try XCTUnwrap(model.tabs.tabs.last)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        _ = model.messageWindows.takePendingOpen()
        /// Turn to a place.
        func turn(to side: Side) {
            model.messageWindows.blur(window.id)
            switch side {
            case .pane:
                model.tabs.selectMailbox()
            case .tab:
                model.tabs.activate(tab)
            case .window:
                model.messageWindows.focus(window.id)
            }
        }
        turn(to: restored)
        await model.openQuickReply(.reply)
        let reader: ReaderModel = model.activeReader
        let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply)
        quick.compose.setAddresses(.to, "ann@example.com, ")
        quick.setUserText("a")
        if isDiscard {
            await model.discardQuickReply()
        } else {
            _ = await quick.compose.send()
            quick.close()
            await model.queuedRefreshTask?.value
        }
        turn(to: pressed)
        if pressed != restored {
            await model.openQuickReply(.reply)
        }
        model.editors.giveUp()
        let own: MailWindow = model.windowInFront
        let keys: KeyWindow = KeyWindow(model, messageWindow: own.isMessageWindow ? window.id : nil)
        defer { keys.close() }
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try keys.type("#e")
        switch meanwhile {
        case .nothing, .closeWindow:
            break
        case .click:
            try KeyPresses.click(in: keys.window)
        case .otherTab:
            model.tabs.activate(another)
        case .escape:
            try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: keys.window)
        }
        let front: MailTab? = model.tabs.active
        await undoing.value
        XCTAssertTrue(quick.isOpen, name)
        XCTAssertEqual(quick.userText, "a", name)
        let isRaised: Bool = model.messageWindows.pendingOpen == [window.id]
        if meanwhile == .nothing {
            switch restored {
            case .pane:
                XCTAssertNil(model.tabs.active, name)
            case .tab:
                XCTAssertTrue(model.tabs.active === tab, name)
            case .window:
                XCTAssertTrue(model.tabs.active === front, name)
            }
            XCTAssertEqual(isRaised, restored == .window && pressed != .window, name)
            let home: MailWindow = model.window(of: reader)
            XCTAssertEqual(model.editors.expected(from: .mail(home))?.editor, quick.compose.id, name)
            XCTAssertTrue(model.keepsKeys(of: own), "until its window is in front: \(name)")
            // Its window comes in front, and its text has the keyboard.
            turn(to: restored == .window ? .window : model.tabs.active == nil ? .pane : .tab)
        } else {
            XCTAssertTrue(model.tabs.active === front, name)
            XCTAssertFalse(isRaised, name)
            XCTAssertNil(model.editors.expected(from: .mail(own)), name)
        }
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9], name)
    }
}
