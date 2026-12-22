import RimuCore
import XCTest

@testable import RimuUI

/// Which message or saved reply a command answers when the conversation
/// is still loading, a closed box holds nothing, or a menu's highlight
/// moves (the reviews of the twenty-fifth and twenty-sixth reply in
/// docs/outgoing-signing-review.md).
@MainActor
final class QuickReplyTargetTests: XCTestCase {
    /// A fake with the fixture's conversation (thread 100, messages 1...3,
    /// open on row 1) and a model over it.
    ///
    /// - Returns: The fake and the model.
    private func makeModel() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        return (service, await QuickReplyFixtures.makeModel(service))
    }

    /// Wait until every task started so far has had its turn.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
    }

    /// Save a reply to a message of the conversation, as another window would.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - message: The message it answers.
    ///   - recipient: Its To.
    ///   - text: Its text.
    /// - Returns: The draft's id.
    private func saveReply(_ service: FakeMailService, to message: UInt64, recipient: String, text: String) throws -> Int64 {
        try service.saveDraft(
            draftId: nil,
            draft: ComposeDraft(accountID: 1, to: recipient, subject: "Re: 1", markdown: text, inReplyTo: message).info())
    }

    /// A child row is selected, and Reply, Reply all or Forward is asked
    /// for while its conversation loads, once it is loaded, or with the
    /// reader empty: the child's message is answered, not the row's.
    func testAReplyAnswersTheSelectedChildWhileItsConversationLoads() async throws {
        for command in [MailCommand.reply, .replyAll, .forward] {
            for moment in ["loading", "loaded", "list only"] {
                let name: String = "\(command), \(moment)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                service.threadOutgoingDelay = moment == "loading" ? 0.3 : 0
                let showing: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
                if moment == "loading" {
                    try await QuickReplyFixtures.waitUntil { model.list.selectedChildID == 2 }
                    XCTAssertTrue(model.reader.state.messages.isEmpty, name)
                } else {
                    await showing.value
                }
                if moment == "list only" {
                    model.reader.clear()
                }
                XCTAssertTrue(model.canPerform(command), name)
                model.start(command, in: model.reader)
                await showing.value
                try await settle()

                let compose: ComposeModel
                if moment == "list only" {
                    compose = try XCTUnwrap(model.compose.models.values.first, name)
                } else {
                    let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                    XCTAssertEqual(quick.targetID, 2, name)
                    XCTAssertEqual(quick.newestID, model.reader.state.messages.last?.id, name)
                    compose = quick.compose
                }
                if command == .forward {
                    XCTAssertEqual(compose.draft.forwardOf, 2, name)
                    XCTAssertEqual(compose.draft.quoted?.html.contains("Body 2"), true, name)
                } else {
                    XCTAssertEqual(compose.draft.inReplyTo, 2, name)
                    XCTAssertEqual(compose.draft.info().to, ["sender2@example.com"], name)
                    XCTAssertTrue(compose.draft.markdown.contains("> quoted 2"), name)
                }
            }
        }
    }

    /// Reply is opened and closed with nothing typed, then another
    /// window saves a reply to Ben in the conversation: the idle field
    /// shows Ben's, whether or not it was restored yet, and opens it.
    func testAnUntouchedBoxDoesNotHideTheSavedReplyShown() async throws {
        for restored in [false, true] {
            for placed in [false, true] {
                let name: String = "restored: \(restored), from the field: \(placed)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                await model.openQuickReply(.reply, to: 3)
                XCTAssertTrue(model.handleQuickReplyKey(.compose(.escape)), name)
                try await settle()
                XCTAssertEqual(model.reader.quickReply?.hasDraft, false, name)
                let saved: Int64 = try saveReply(service, to: 2, recipient: "ben@example.com", text: "For Ben only")
                await model.refreshDrafts()
                if restored {
                    await model.loadSavedQuickReply(in: model.reader)
                    XCTAssertEqual(model.reader.quickReply?.compose.savedDraftID, saved, name)
                }
                switch model.currentReply(in: model.reader) {
                case .written(let quick):
                    XCTAssertEqual(quick.compose.savedDraftID, saved, name)
                case .saved(let entry):
                    XCTAssertEqual(entry.id, saved, name)
                case .nothing:
                    XCTFail(name)
                }

                await model.openQuickReply(nil, in: placed ? model.quickReplyPlace(in: model.reader) : nil)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                XCTAssertTrue(quick.isOpen, name)
                XCTAssertEqual(quick.compose.savedDraftID, saved, name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("For Ben only"), name)
                XCTAssertEqual(quick.compose.draft.info().to, ["ben@example.com"], name)
                await model.sendQuickReply()
                XCTAssertEqual(try service.outbox(accountId: 1).map(\.recipients), [["ben@example.com"]], name)
                XCTAssertEqual(service.savedDraftCount, 0, name)
            }
        }
    }

    /// The idle field is empty when it is clicked, and a reply to Anna is
    /// saved, or restored into the field too, before the task runs: her
    /// reply is not opened. The message selected at the click is
    /// answered, or nothing opens when the field shows her reply by now.
    func testAReplySavedAfterTheClickOnAnEmptyFieldIsNotOpened() async throws {
        for restored in [false, true] {
            for untouchedBox in [false, true] {
                let name: String = "restored: \(restored), untouched box: \(untouchedBox)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                if untouchedBox {
                    await model.openQuickReply(.reply, to: 2)
                    XCTAssertTrue(model.handleQuickReplyKey(.compose(.escape)), name)
                }
                let place: QuickReplyPlace = try XCTUnwrap(model.quickReplyPlace(in: model.reader))
                let target: UInt64 = try XCTUnwrap(place.target)
                let saved: Int64 = try saveReply(service, to: 3, recipient: "anna@example.com", text: "For Anna")
                await model.refreshDrafts()
                if restored {
                    await model.loadSavedQuickReply(in: model.reader)
                }
                await model.openQuickReply(nil, in: place)

                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                XCTAssertEqual(quick.isOpen, !restored, name)
                if restored {
                    XCTAssertEqual(quick.compose.savedDraftID, saved, name)
                } else {
                    XCTAssertNil(quick.compose.savedDraftID, name)
                    XCTAssertEqual(quick.targetID, target, name)
                    XCTAssertEqual(quick.compose.draft.info().to, ["sender\(target)@example.com"], name)
                    XCTAssertFalse(quick.compose.draft.markdown.contains("For Anna"), name)
                }
                XCTAssertEqual(service.savedDraftCount, 1, name)
            }
        }
    }

    /// Return is pressed on Reply in a row's menu, and the highlight
    /// moves to Reply All before the task runs: Reply runs. Once another
    /// row's menu is open, the same row's again, or none, nothing does.
    func testReturnInTheRowMenuRunsTheItemHighlightedAtThePress() async throws {
        for change in ["highlight", "other menu", "reopened", "closed"] {
            let (service, model): (FakeMailService, AppModel) = await makeModel()
            service.addMessages([4], to: 10, read: true)
            service.setThread([4], threadId: 200)
            await model.list.reload()
            model.openRowMenu(.conversation(1), at: .zero)
            let entries: [RowMenuEntry] = try XCTUnwrap(model.rowMenu).entries
            model.highlightRowMenu(try XCTUnwrap(entries.firstIndex(of: .item(.reply, enabled: true))))
            let press: RowMenuPress? = model.highlightedRowMenuPress()
            let running: Task<Void, Never> = Task { @MainActor in await model.chooseRowMenu(press) }
            switch change {
            case "highlight":
                model.highlightRowMenu(try XCTUnwrap(entries.firstIndex(of: .item(.replyAll, enabled: true))))
            case "other menu":
                model.openRowMenu(.conversation(4), at: .zero)
                XCTAssertNotNil(model.rowMenu, change)
            case "reopened":
                model.closeRowMenu()
                model.openRowMenu(.conversation(1), at: .zero)
                XCTAssertNotNil(model.rowMenu, change)
            default:
                model.closeRowMenu()
            }
            await running.value

            if change == "highlight" {
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                XCTAssertEqual(quick.mode, .reply)
                XCTAssertEqual(quick.compose.draft.info().cc, [])
                XCTAssertNil(model.rowMenu)
            } else {
                XCTAssertNil(model.reader.quickReply, change)
                XCTAssertEqual(model.compose.models.count, 0, change)
                XCTAssertEqual(model.rowMenu != nil, change != "closed", change)
            }
        }
    }

    /// Reply or Reply All to message 3 is opened and closed with nothing
    /// typed, then message 2 is selected in the same conversation: the
    /// idle field shows no reply, and a click on it starts a reply to
    /// message 2 alone. With text typed the field shows that draft, and
    /// opens it as it was.
    func testAnEmptyFieldStartsAFreshReplyToTheSelectedMessage() async throws {
        for mode in [QuickReplyMode.reply, .replyAll] {
            for typed in [false, true] {
                let name: String = "\(mode), typed: \(typed)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                await model.openQuickReply(mode, to: 3)
                if typed {
                    try XCTUnwrap(model.reader.quickReply).setUserText("For everyone")
                }
                XCTAssertTrue(model.handleQuickReplyKey(.compose(.escape)), name)
                try await settle()
                await model.show(1, markRead: false, child: 2)
                let place: QuickReplyPlace = try XCTUnwrap(model.quickReplyPlace(in: model.reader))
                XCTAssertEqual(place.showedNothing, !typed, name)
                XCTAssertEqual(place.target, 2, name)
                await model.openQuickReply(nil, in: place)

                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                XCTAssertTrue(quick.isOpen, name)
                XCTAssertEqual(quick.mode, typed ? mode : .reply, name)
                XCTAssertEqual(quick.targetID, typed ? 3 : 2, name)
                XCTAssertTrue(quick.compose.draft.markdown.contains(typed ? "> quoted 3" : "> quoted 2"), name)
                if !typed {
                    quick.setUserText("For Ben only")
                }
                let team: [String] = typed && mode == .replyAll ? ["carl@example.com"] : []
                await model.sendQuickReply()
                XCTAssertEqual(
                    try service.outbox(accountId: 1).map(\.recipients), [["sender\(typed ? 3 : 2)@example.com"] + team], name)
            }
        }
    }

    /// Message 2 is selected while the conversation still loads for its
    /// row, and that first load ends last: replies go to message 2.
    func testAnOvertakenLoadDoesNotChangeWhatReplyAnswers() async throws {
        for command in [MailCommand.reply, .replyAll, .forward] {
            let name: String = "\(command)"
            let (service, model): (FakeMailService, AppModel) = await makeModel()
            model.reader.clear()
            let held: HeldCall = HeldCall()
            service.threadMessagesHook = { held.wait() }
            let first: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.threadMessagesHook = nil
            await model.show(1, markRead: false, child: 2)
            XCTAssertEqual(model.reader.replyTargetID, 2, name)
            held.release()
            await first.value
            XCTAssertEqual(model.list.selectedChildID, 2, name)
            XCTAssertEqual(model.reader.replyTargetID, 2, name)
            XCTAssertEqual(model.reader.focusedID, 2, name)
            model.start(command, in: model.reader)
            try await settle()
            try assertAnswers(2, command, model.reader.quickReply, name)
        }
    }

    /// The conversation of the selected message cannot be read and only
    /// its row is shown: replies still go to the selected message, with
    /// no "latest" named. The message is shown, and stays the target,
    /// once the conversation can be read. The row's own message is
    /// answered when the user turns to it.
    func testAFailedLoadDoesNotChangeWhatReplyAnswers() async throws {
        for command in [MailCommand.reply, .replyAll, .forward] {
            let name: String = "\(command)"
            let (service, model): (FakeMailService, AppModel) = await makeModel()
            service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
            await model.show(1, markRead: false, child: 2)
            XCTAssertEqual(model.reader.state.messages.map(\.id), [1], name)
            XCTAssertEqual(model.reader.replyTargetID, 2, name)
            model.start(command, in: model.reader)
            try await settle()
            try assertAnswers(2, command, model.reader.quickReply, name)
            XCTAssertNil(model.reader.quickReply?.newestID, name)
            XCTAssertEqual(model.reader.quickReply?.isEarlier, false, name)

            service.threadMessagesHook = nil
            await model.refreshLive()
            XCTAssertEqual(model.reader.state.messages.count, 3, name)
            XCTAssertEqual(model.reader.state.messages.filter(\.isExpanded).map(\.id), [2], name)
            XCTAssertEqual(model.reader.replyTargetID, 2, name)
            XCTAssertEqual(model.reader.quickReply?.newestID, model.reader.state.messages.last?.id, name)
        }
        let (service, model): (FakeMailService, AppModel) = await makeModel()
        service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
        await model.show(1, markRead: false, child: 2)
        await model.expandMessage(1)
        XCTAssertEqual(model.reader.replyTargetID, 1)
    }

    /// The conversation holds messages 1, 2 and 3 (the newest), its row
    /// is message 1, and Reply to message 2 is pressed while it loads.
    /// Whichever of the draft and the conversation is read first, "Reply
    /// to the latest instead" goes to message 3.
    func testTheLatestIsTheConversationsNewestMessage() async throws {
        for draftFirst in [true, false] {
            let name: String = "draft first: \(draftFirst)"
            let (service, model): (FakeMailService, AppModel) = await makeModel()
            model.reader.clear()
            for id in [UInt64(1), 2, 3] {
                service.updateMessage(id) { $0.date = 1_000 + Int64(id) }
            }
            let held: HeldCall = HeldCall()
            service.threadMessagesHook = { held.wait() }
            service.replyDraftDelay = draftFirst ? 0 : 0.3
            let showing: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            // Only the reader's own read is held, not the check of the reply.
            service.threadMessagesHook = nil
            model.start(.reply, in: model.reader)
            if draftFirst {
                try await QuickReplyFixtures.waitUntil { model.reader.quickReply != nil }
                XCTAssertEqual(model.reader.quickReply?.isEarlier, false, name)
            }
            held.release()
            await showing.value
            XCTAssertEqual(model.reader.quickReply != nil, draftFirst, name)
            try await QuickReplyFixtures.waitUntil { model.reader.quickReply != nil }
            XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3], name)

            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
            XCTAssertEqual(quick.targetID, 2, name)
            XCTAssertEqual(quick.newestID, 3, name)
            XCTAssertTrue(quick.isEarlier, name)
            await model.replyToLatestInstead()
            XCTAssertEqual(quick.targetID, 3, name)
            XCTAssertEqual(quick.compose.draft.info().to, ["sender3@example.com"], name)
            XCTAssertFalse(quick.isEarlier, name)
        }
    }

    /// Check that a box answers a message as a command does.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - command: Reply, Reply all or Forward.
    ///   - quick: The box.
    ///   - name: What the test was doing.
    private func assertAnswers(_ message: UInt64, _ command: MailCommand, _ quick: QuickReplyModel?, _ name: String) throws {
        let quick: QuickReplyModel = try XCTUnwrap(quick, name)
        XCTAssertEqual(quick.targetID, message, name)
        if command == .forward {
            XCTAssertEqual(quick.compose.draft.forwardOf, message, name)
            XCTAssertEqual(quick.compose.draft.quoted?.html.contains("Body \(message)"), true, name)
        } else {
            XCTAssertEqual(quick.compose.draft.inReplyTo, message, name)
            XCTAssertEqual(quick.compose.draft.info().to, ["sender\(message)@example.com"], name)
            XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted \(message)"), name)
        }
    }
}
