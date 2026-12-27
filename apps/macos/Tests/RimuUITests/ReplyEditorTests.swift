import AppKit
import Carbon
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Settings › General › "Reply and forward in": replies and forwards open in
/// the quick reply, a compose window or one in Zen, whatever command asks
/// for them, and one already begun goes on in the chosen editor.
@MainActor
final class ReplyEditorTests: XCTestCase {
    /// The editors that are compose windows.
    private static let windows: [ReplyEditor] = [.fullEditor, .zen]

    /// The quick reply fixture with an editor chosen.
    ///
    /// - Parameters:
    ///   - editor: The choice.
    ///   - service: The fake.
    /// - Returns: The model, with the conversation open.
    private func makeModel(_ editor: ReplyEditor, _ service: FakeMailService) async -> AppModel {
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.general.replyEditor = editor
        return model
    }

    /// The editor of the one window that was asked for.
    ///
    /// - Parameters:
    ///   - model: The model.
    ///   - name: What the test was doing.
    /// - Returns: The editor.
    private func openedWindow(_ model: AppModel, _ name: String = "") throws -> ComposeModel {
        // No window of the test takes the keys, so the next command would wait for it.
        model.editors.giveUp()
        let ids: [UUID] = model.compose.takePendingOpen()
        XCTAssertEqual(ids.count, 1, name)
        return try XCTUnwrap(model.compose.model(for: XCTUnwrap(ids.first, name)), name)
    }

    /// Put one conversation of three messages in the list, not open.
    ///
    /// - Parameters:
    ///   - editor: The choice.
    ///   - service: The fake.
    /// - Returns: The model.
    private func makeList(_ editor: ReplyEditor, _ service: FakeMailService) async -> AppModel {
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        model.general.replyEditor = editor
        await model.loadInitialState()
        await model.selectMailbox(10)
        return model
    }

    // MARK: Which editor opens

    /// Reply, reply all, forward and a message's own button, for each choice.
    func testEveryCommandOpensTheChosenEditor() async throws {
        let ways: [(name: String, mode: QuickReplyMode, target: UInt64, start: @MainActor (AppModel) async -> Void)] = [
            ("reply", .reply, 1, { await $0.start(.reply).value }),
            ("reply all", .replyAll, 1, { await $0.start(.replyAll).value }),
            ("forward", .forward, 1, { await $0.start(.forward).value }),
            ("a message's button", .reply, 3, { await $0.startReplying(to: 3, in: nil).value }),
        ]
        for editor in ReplyEditor.allCases {
            for way in ways {
                let name: String = "\(way.name), \(editor)"
                let model: AppModel = await makeModel(editor, QuickReplyFixtures.makeService())
                await way.start(model)
                switch editor {
                case .quickReply:
                    let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                    XCTAssertTrue(quick.isOpen, name)
                    XCTAssertEqual(quick.mode, way.mode, name)
                    XCTAssertEqual(quick.targetID, way.target, name)
                    XCTAssertEqual(model.compose.takePendingOpen(), [], name)
                case .fullEditor, .zen:
                    let window: ComposeModel = try openedWindow(model, name)
                    XCTAssertNil(model.reader.quickReply, name)
                    XCTAssertEqual(window.isZen, editor == .zen, name)
                    XCTAssertEqual(window.answeredMessage, way.target, name)
                    XCTAssertEqual(window.isForward, way.mode == .forward, name)
                    XCTAssertEqual(window.initialFocus, way.mode == .forward ? .to : .body, name)
                }
            }
        }
    }

    /// A message of the list that is not open: a compose window for every
    /// choice, in Zen only when that is chosen.
    func testMailThatIsNotOpen() async throws {
        for editor in ReplyEditor.allCases {
            let model: AppModel = await makeList(editor, QuickReplyFixtures.makeService())
            await model.reply(to: 1, all: false)
            let reply: ComposeModel = try openedWindow(model)
            XCTAssertEqual(reply.isZen, editor == .zen)
            XCTAssertEqual(reply.initialFocus, .body)
            await model.forward(1)
            let forward: ComposeModel = try openedWindow(model)
            XCTAssertFalse(forward === reply)
            XCTAssertEqual(forward.isZen, editor == .zen)
            XCTAssertEqual(forward.initialFocus, .to)
            XCTAssertNil(model.reader.quickReply)
        }
    }

    /// New messages and drafts opened from Drafts use the full editor.
    func testNewMailAndSavedDraftsAreNotInZen() async throws {
        let model: AppModel = await makeModel(.zen, QuickReplyFixtures.makeService())
        model.composeNew()
        XCTAssertFalse(try openedWindow(model).isZen)
        await model.start(.reply).value
        let reply: ComposeModel = try openedWindow(model)
        reply.setMarkdown("Thanks" + reply.draft.markdown)
        await model.compose.beginClosingWindow(reply).value
        await model.refreshDrafts()
        await model.openSavedDraft(try XCTUnwrap(model.drafts.first).id)
        XCTAssertFalse(try openedWindow(model).isZen)
    }

    // MARK: A reply already begun

    /// An open or closed box goes to the chosen editor with its text,
    /// recipients and attachments, and is one draft still.
    func testABegunBoxMovesToTheChosenEditor() async throws {
        for editor in Self.windows {
            for isOpen in [true, false] {
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let model: AppModel = await makeModel(.quickReply, service)
                await model.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                quick.setUserText("Noon works")
                quick.compose.setAddresses(.cc, "ben@example.com, ")
                quick.compose.attach([
                    IncomingFile(filename: "plan.txt", mime: "text/plain", data: Data("plan".utf8))
                ])
                if !isOpen {
                    model.closeQuickReply()
                    try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID != nil }
                }
                model.general.replyEditor = editor
                await model.reply(all: false)
                let window: ComposeModel = try openedWindow(model)
                XCTAssertTrue(window === quick.compose)
                XCTAssertNil(model.reader.quickReply)
                XCTAssertEqual(window.isZen, editor == .zen)
                XCTAssertTrue(window.draft.markdown.hasPrefix("Noon works"))
                XCTAssertEqual(window.addresses(.cc), "ben@example.com, ")
                XCTAssertEqual(window.draft.listedAttachments.map(\.filename), ["plan.txt"])
                await model.compose.beginClosingWindow(window).value
                await model.refreshDrafts()
                XCTAssertEqual(model.drafts.count, 1)
            }
        }
    }

    /// The saved draft of the conversation opens in the chosen editor, from
    /// the open conversation and from the list.
    func testASavedDraftGoesOnInTheChosenEditor() async throws {
        for editor in Self.windows {
            for isConversationOpen in [true, false] {
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let first: AppModel = await makeModel(.quickReply, service)
                await first.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(first.reader.quickReply)
                quick.setUserText("Noon works")
                first.closeQuickReply()
                try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID != nil }

                let model: AppModel =
                    isConversationOpen ? await makeModel(editor, service) : await makeList(editor, service)
                if isConversationOpen {
                    await model.reply(all: false)
                } else {
                    await model.reply(to: 1, all: false)
                }
                let window: ComposeModel = try openedWindow(model)
                XCTAssertEqual(window.savedDraftID, quick.compose.savedDraftID)
                XCTAssertEqual(window.isZen, editor == .zen)
                XCTAssertTrue(window.draft.markdown.hasPrefix("Noon works"))
                XCTAssertNil(model.reader.quickReply)
            }
        }
    }

    /// A draft that is in a window already: that comes forward, in Zen or
    /// not as it is, before its first save too.
    func testADraftInAWindowComesForward() async throws {
        for isConversationOpen in [true, false] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel =
                isConversationOpen ? await makeModel(.zen, service) : await makeList(.zen, service)
            /// Ask for the reply once more.
            func reply() async {
                if isConversationOpen {
                    await model.reply(all: false)
                } else {
                    await model.reply(to: 1, all: false)
                }
            }
            await reply()
            let window: ComposeModel = try openedWindow(model)
            await reply()
            XCTAssertTrue(try openedWindow(model) === window, "untouched")
            window.setMarkdown("Noon works" + window.draft.markdown)
            window.toggleZen()
            await reply()
            XCTAssertTrue(try openedWindow(model) === window, "not saved")
            XCTAssertFalse(window.isZen)
            XCTAssertEqual(model.compose.models.count, 1)
        }
    }

    /// Reply all after an untouched reply in a window is a message of its own.
    func testAnotherModeOpensItsOwnWindow() async throws {
        let model: AppModel = await makeModel(.fullEditor, QuickReplyFixtures.makeService())
        await model.start(.reply).value
        let reply: ComposeModel = try openedWindow(model)
        await model.start(.replyAll).value
        XCTAssertFalse(try openedWindow(model) === reply)
        await model.start(.forward).value
        let forward: ComposeModel = try openedWindow(model)
        XCTAssertTrue(forward.isForward)
        XCTAssertEqual(model.compose.models.count, 3)
    }

    /// A reply and a forward of one conversation, both begun in windows:
    /// each command brings its own forward, also once they are saved, and
    /// never changes the other.
    func testAReplyAndAForwardSideBySide() async throws {
        let model: AppModel = await makeModel(.fullEditor, QuickReplyFixtures.makeService())
        await model.start(.reply).value
        let reply: ComposeModel = try openedWindow(model)
        reply.setMarkdown("Noon works" + reply.draft.markdown)
        await model.start(.forward).value
        let forward: ComposeModel = try openedWindow(model)
        XCTAssertFalse(forward === reply)
        forward.setMarkdown("FYI" + forward.draft.markdown)
        for isSaved in [false, true] {
            if isSaved {
                await reply.saveNow()
                await forward.saveNow()
                await model.refreshDrafts()
            }
            await model.start(.reply).value
            XCTAssertTrue(try openedWindow(model) === reply)
            await model.start(.forward).value
            XCTAssertTrue(try openedWindow(model) === forward)
        }
        // Closed, each is opened again by its own command, also over the other's closed box.
        for editor in [reply, forward] {
            await model.compose.closeWindow(editor)
        }
        await model.refreshDrafts()
        XCTAssertEqual(model.savedQuickReplyEntry(threadID: 100)?.id, reply.savedDraftID)
        for (command, editor) in [(MailCommand.forward, forward), (.reply, reply)] {
            await model.start(command).value
            let again: ComposeModel = try openedWindow(model)
            XCTAssertEqual(again.savedDraftID, editor.savedDraftID)
            XCTAssertEqual(again.draft.markdown, editor.draft.markdown)
            await model.compose.closeWindow(again)
            await model.refreshDrafts()
        }
        XCTAssertEqual(model.drafts.count, 2)
    }

    /// The saved forward is still read when the user goes to another
    /// conversation: it opens over that one neither with nor without the
    /// saved reply in the box, and both stay saved.
    func testASavedForwardOfAConversationThatIsLeft() async throws {
        for editor in Self.windows {
            for hasBox in [false, true] {
                let name: String = "\(editor), box: \(hasBox)"
                let service: FakeMailService = QuickReplyFixtures.makeService()
                service.addMessages([9], to: 10, read: true)
                let model: AppModel = await makeModel(editor, service)
                var begun: [ComposeModel] = []
                for command in [MailCommand.reply, .forward] {
                    await model.start(command).value
                    let draft: ComposeModel = try openedWindow(model, name)
                    draft.setMarkdown("Text" + draft.draft.markdown)
                    begun.append(draft)
                }
                for draft in begun {
                    await model.compose.closeWindow(draft)
                }
                await model.refreshDrafts()
                if hasBox {
                    await model.loadSavedQuickReply(in: model.reader)
                    XCTAssertEqual(model.reader.quickReply?.isOpen, false, name)
                }
                let read: Int = service.calls.filter { $0 == "loadDraft" }.count
                service.loadDelay = 0.3
                let forward: Task<Void, Never> = model.start(.forward)
                try await QuickReplyFixtures.waitUntil { service.calls.filter { $0 == "loadDraft" }.count > read }
                await model.open(9)
                await forward.value
                XCTAssertEqual(model.compose.takePendingOpen(), [], name)
                XCTAssertTrue(model.compose.models.isEmpty, name)
                XCTAssertFalse(model.suspendsWindowShortcuts, name)
                await model.refreshDrafts()
                XCTAssertEqual(model.drafts.count, 2, name)
            }
        }
    }

    /// A window closed and asked for again while its text is still being
    /// written stays, with one draft.
    func testAWindowAskedForWhileItCloses() async throws {
        let model: AppModel = await makeModel(.zen, QuickReplyFixtures.makeService())
        await model.start(.reply).value
        let reply: ComposeModel = try openedWindow(model)
        reply.setMarkdown("Noon works" + reply.draft.markdown)
        let closing: Task<Void, Never> = model.compose.beginClosingWindow(reply)
        await model.start(.reply).value
        await closing.value
        XCTAssertTrue(try openedWindow(model) === reply)
        XCTAssertTrue(reply.isZen)
        await model.compose.closeWindow(reply)
        XCTAssertTrue(model.compose.models.isEmpty)
        await model.refreshDrafts()
        XCTAssertEqual(model.drafts.count, 1)
    }

    /// Tab in Zen's To line finishes the address and goes on to the text.
    func testTabGoesFromZensToLineToTheText() async throws {
        let model: AppModel = await makeModel(.zen, QuickReplyFixtures.makeService())
        await model.start(.forward).value
        let draft: ComposeModel = try openedWindow(model)
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 1040, height: 760))
        window.contentView = NSHostingView(rootView: ComposeWindow(model: draft, center: model.compose))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        try await QuickReplyFixtures.waitUntil { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        draft.setTyping("anna@example.com", in: .to)
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<2 where (window.firstResponder as? NSTextView)?.isFieldEditor == true {
            try KeyPresses.press("\t", keyCode: kVK_Tab, in: window)
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual((window.firstResponder as? NSTextView)?.isFieldEditor, false)
        XCTAssertEqual(draft.chips(in: .to).count, 1)
        XCTAssertEqual((window.firstResponder as? NSTextView)?.selectedRange(), NSRange(location: 0, length: 0), "before the signature")
        XCTAssertTrue(draft.showsRecipientsInZen)
    }

    /// In the list a forward goes on with the forward of that message, never with its reply.
    func testAForwardFromTheListKeepsToForwards() async throws {
        let model: AppModel = await makeList(.fullEditor, QuickReplyFixtures.makeService())
        await model.reply(to: 1, all: false)
        let reply: ComposeModel = try openedWindow(model)
        reply.setMarkdown("Noon works" + reply.draft.markdown)
        await model.forward(1)
        let forward: ComposeModel = try openedWindow(model)
        XCTAssertFalse(forward === reply)
        forward.setMarkdown("FYI" + forward.draft.markdown)
        await model.compose.beginClosingWindow(forward).value
        await model.refreshDrafts()
        await model.forward(1)
        let again: ComposeModel = try openedWindow(model)
        XCTAssertEqual(again.savedDraftID, forward.savedDraftID)
        XCTAssertTrue(again.draft.markdown.hasPrefix("FYI"))
        await model.reply(to: 1, all: false)
        XCTAssertTrue(try openedWindow(model) === reply)
    }

    /// A blank box left open from before gives way to the window.
    func testABlankBoxGivesWay() async throws {
        let model: AppModel = await makeModel(.quickReply, QuickReplyFixtures.makeService())
        await model.start(.reply).value
        XCTAssertNotNil(model.reader.quickReply)
        model.editors.giveUp()
        model.general.replyEditor = .fullEditor
        await model.start(.reply).value
        _ = try openedWindow(model)
        XCTAssertNil(model.reader.quickReply)
    }

    // MARK: Keys and failures

    /// What is typed right after the key is in the new window's text, for a
    /// forward in its To field, in Zen too.
    func testTheKeysAfterTheCommandAreTyped() async throws {
        for editor in Self.windows {
            for mode in [QuickReplyMode.reply, .forward] {
                let name: String = "\(mode), \(editor)"
                let model: AppModel = await makeModel(editor, QuickReplyFixtures.makeService())
                let keys: KeyWindow = KeyWindow(model)
                defer { keys.close() }
                let task: Task<Void, Never> = model.start(mode == .forward ? .forward : .reply)
                try keys.type("hi")
                await task.value
                // Not `openedWindow`, which drops the keys.
                let id: UUID = try XCTUnwrap(model.compose.takePendingOpen().first, name)
                let draft: ComposeModel = try XCTUnwrap(model.compose.model(for: id), name)
                let window: NSWindow = KeyPresses.makeWindow()
                window.setContentSize(NSSize(width: 1040, height: 760))
                window.contentView = NSHostingView(rootView: ComposeWindow(model: draft, center: model.compose))
                window.contentView?.layoutSubtreeIfNeeded()
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(200))
                // No window of a test is the key window: this says so in its place.
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
                try await QuickReplyFixtures.waitUntil {
                    mode == .forward ? draft.typing(in: .to) == "hi" : draft.draft.markdown.hasPrefix("hi")
                }
                XCTAssertFalse(model.suspendsWindowShortcuts, name)
            }
        }
    }

    /// A conversation has a Reply All with Carl in Cc, in its window or saved
    /// and closed. It comes forward with its text and recipients. `r` resumes
    /// it with the keys; Reply and Reply All chosen by name, in the row's menu
    /// or at the message, may be meant for other people, so nothing typed for
    /// them goes into it as long as it goes to Carl too.
    func testAReplyChosenByNameKeepsItsKeysFromAWiderDraft() async throws {
        /// Choose an item of the row's menu.
        func choose(_ item: RowMenuItem, in model: AppModel) -> Task<Void, Never> {
            model.openRowMenu(.conversation(1), at: .zero)
            return model.startRowMenu(model.rowMenuPress(item))
        }
        let ways: [(name: String, typed: String, start: @MainActor (AppModel) -> Task<Void, Never>)] = [
            ("r", "hi", { $0.start(.reply) }),
            ("menu, Reply", "", { choose(.reply, in: $0) }),
            ("menu, Reply All", "", { choose(.replyAll, in: $0) }),
            ("the message's Reply", "", { $0.startReplying(to: 1, in: nil) }),
        ]
        /// What the reading pane shows: nothing, the conversation, or that with its saved forward in the closed box.
        enum Pane: CaseIterable {
            case empty, conversation, forward
        }
        for editor in Self.windows {
            for pane in Pane.allCases {
                for isClosed in [false, true] {
                    for way in ways where pane != .empty || way.name != "the message's Reply" {
                        let name: String = "\(way.name), \(editor), \(pane), \(isClosed ? "closed" : "open")"
                        let model: AppModel = await makeModel(editor, QuickReplyFixtures.makeService())
                        let wide: ComposeModel = try await begin(.replyAll, in: model, cc: "carl@example.com")
                        if pane == .forward {
                            // While the reply has a window: a closed one would become the forward.
                            let forward: ComposeModel = try await begin(.forward, in: model, cc: nil)
                            await model.compose.closeWindow(forward)
                        }
                        if isClosed {
                            await model.compose.closeWindow(wide)
                        }
                        await model.refreshDrafts()
                        switch pane {
                        case .empty:
                            // The row stays selected, its conversation is not open.
                            model.reader.clear()
                        case .conversation:
                            break
                        case .forward:
                            model.general.replyEditor = .quickReply
                            await model.loadSavedQuickReply(in: model.reader)
                            model.general.replyEditor = editor
                            XCTAssertEqual(model.reader.quickReply?.mode, .forward, name)
                        }
                        let opened: (typed: String, draft: ComposeModel) = try await typing("hi", after: way.start, in: model, name)
                        // A closed reply is made a reply to the sender first, so what was typed goes on in it.
                        let isChanged: Bool =
                            pane == .conversation && isClosed && ["menu, Reply", "the message's Reply"].contains(way.name)
                        XCTAssertEqual(opened.typed, isChanged ? "hi" : way.typed, name)
                        XCTAssertEqual(opened.draft.savedDraftID, wide.savedDraftID, name)
                        XCTAssertTrue(opened.draft.draft.markdown.hasPrefix("abc"), name)
                        XCTAssertEqual(opened.draft.draft.info().cc, isChanged ? [] : ["carl@example.com"], name)
                    }
                }
            }
        }
    }

    /// A saved Reply whose recipients were changed by hand, in the closed box
    /// or not restored yet: Reply chosen by name brings it forward as it is and
    /// types nothing into it, `r` goes on with it.
    func testAReplyChosenByNameKeepsItsKeysFromOtherRecipients() async throws {
        let ways: [(name: String, typed: String, start: @MainActor (AppModel) -> Task<Void, Never>)] = [
            ("r", "hi", { $0.start(.reply) }),
            (
                "menu, Reply", "",
                {
                    $0.openRowMenu(.conversation(1), at: .zero)
                    return $0.startRowMenu($0.rowMenuPress(.reply))
                }
            ),
            ("the message's Reply", "", { $0.startReplying(to: 1, in: nil) }),
        ]
        for editor in Self.windows {
            for isRestored in [false, true] {
                for (field, address) in [(AddressField.to, "other@example.com"), (.bcc, "erin@example.com")] {
                    for way in ways {
                        let name: String = "\(way.name), \(editor), \(field), \(isRestored ? "in the box" : "not restored")"
                        let model: AppModel = await makeModel(editor, QuickReplyFixtures.makeService())
                        let saved: ComposeModel = try await begin(.reply, in: model, cc: nil)
                        saved.setAddresses(field, address)
                        await saved.saveNow()
                        await model.compose.closeWindow(saved)
                        await model.refreshDrafts()
                        if isRestored {
                            await model.loadSavedQuickReply(in: model.reader)
                            XCTAssertEqual(model.reader.quickReply?.isOpen, false, name)
                        }
                        let opened: (typed: String, draft: ComposeModel) = try await typing("hi", after: way.start, in: model, name)
                        XCTAssertEqual(opened.typed, way.typed, name)
                        XCTAssertEqual(opened.draft.savedDraftID, saved.savedDraftID, name)
                        let info: DraftInfo = opened.draft.draft.info()
                        XCTAssertEqual(field == .to ? info.to : info.bcc, [address], name)
                    }
                }
            }
        }
    }

    /// The same in the box under the conversation, which any window's draft can be restored into.
    func testAReplyChosenByNameKeepsItsKeysFromOtherRecipientsInTheBox() async throws {
        let ways: [(name: String, typed: String, start: @MainActor (AppModel) -> Task<Void, Never>)] = [
            ("r", "hi", { $0.start(.reply) }),
            (
                "menu, Reply", "",
                {
                    $0.openRowMenu(.conversation(1), at: .zero)
                    return $0.startRowMenu($0.rowMenuPress(.reply))
                }
            ),
            ("the message's Reply", "", { $0.startReplying(to: 1, in: nil) }),
        ]
        for isRestored in [false, true] {
            for (field, address) in [(AddressField.to, "other@example.com"), (.bcc, "erin@example.com")] {
                for way in ways {
                    let name: String = "\(way.name), \(field), \(isRestored ? "in the box" : "not restored")"
                    let model: AppModel = await makeModel(.fullEditor, QuickReplyFixtures.makeService())
                    let saved: ComposeModel = try await begin(.reply, in: model, cc: nil)
                    saved.setAddresses(field, address)
                    await saved.saveNow()
                    await model.compose.closeWindow(saved)
                    await model.refreshDrafts()
                    model.general.replyEditor = .quickReply
                    if isRestored {
                        await model.loadSavedQuickReply(in: model.reader)
                    }
                    let main: KeyWindow = KeyWindow(model)
                    defer { main.close() }
                    let task: Task<Void, Never> = way.start(model)
                    try main.type("h")
                    await task.value
                    try main.type("i")
                    try main.focusBox()
                    try await Task.sleep(for: .milliseconds(30))
                    XCTAssertEqual(main.text.string, way.typed, name)
                    let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                    XCTAssertTrue(quick.isOpen, name)
                    XCTAssertEqual(quick.compose.savedDraftID, saved.savedDraftID, name)
                    let info: DraftInfo = quick.compose.draft.info()
                    XCTAssertEqual(field == .to ? info.to : info.bcc, [address], name)
                }
            }
        }
    }

    /// Begin an answer with the text "abc" and save it.
    ///
    /// - Parameters:
    ///   - command: `.reply`, `.replyAll` or `.forward`.
    ///   - model: The app, with the conversation open.
    ///   - cc: Its Cc address, if any.
    /// - Returns: Its editor, in a window.
    private func begin(_ command: MailCommand, in model: AppModel, cc: String?) async throws -> ComposeModel {
        await model.start(command).value
        let draft: ComposeModel = try openedWindow(model)
        draft.setMarkdown("abc" + draft.draft.markdown)
        if let cc {
            draft.setAddresses(.cc, cc)
        }
        await draft.saveNow()
        return draft
    }

    /// Give a command and type before its window has the keyboard.
    ///
    /// - Parameters:
    ///   - keys: Two letters: one while the command runs, one after it.
    ///   - start: The command.
    ///   - model: The app.
    ///   - name: What the test was doing.
    /// - Returns: What the window's text got, and its draft.
    private func typing(
        _ keys: String, after start: @MainActor (AppModel) -> Task<Void, Never>, in model: AppModel, _ name: String
    ) async throws -> (typed: String, draft: ComposeModel) {
        let main: KeyWindow = KeyWindow(model)
        defer { main.close() }
        let task: Task<Void, Never> = start(model)
        try main.type(String(keys.prefix(1)))
        await task.value
        try main.type(String(keys.suffix(1)))
        XCTAssertTrue(model.keepsKeys(of: model.mainWindow), "they do not act on the mail: \(name)")
        let ids: [UUID] = model.compose.takePendingOpen()
        XCTAssertEqual(ids.count, 1, name)
        let id: UUID = try XCTUnwrap(ids.first, name)
        let own: ComposeKeyWindow = ComposeKeyWindow(model, draft: id)
        defer { own.close() }
        model.compose.windowBecameKey(id)
        own.window.makeFirstResponder(own.text)
        try await Task.sleep(for: .milliseconds(30))
        return (own.text.string, try XCTUnwrap(model.compose.model(for: id), name))
    }

    /// A failure opens nothing and says what it says for the quick reply.
    func testFailuresSayTheSame() async throws {
        for editor in Self.windows {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await makeModel(editor, service)
            service.failReads(of: ["replyDraft", "forwardDraft"], with: RimuError.Invalid(message: "busy"))
            await model.start(.reply).value
            XCTAssertNotNil(model.notice)
            await model.start(.forward).value
            XCTAssertEqual(model.errorToast, .forwardNotStarted)
            XCTAssertEqual(model.compose.takePendingOpen(), [])
            XCTAssertTrue(model.compose.models.isEmpty)
            XCTAssertNil(model.reader.quickReply)
        }
    }

    /// The conversation was left while its reply was read: nothing opens.
    func testARequestWhoseConversationIsLeftOpensNothing() async throws {
        for editor in Self.windows {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            service.addMessages([9], to: 10, read: true)
            let model: AppModel = await makeModel(editor, service)
            service.replyDraftDelay = 0.2
            let task: Task<Void, Never> = model.start(.reply)
            try await Task.sleep(for: .milliseconds(30))
            await model.open(9)
            await task.value
            XCTAssertEqual(model.compose.takePendingOpen(), [])
            XCTAssertTrue(model.compose.models.isEmpty)
        }
    }
}
