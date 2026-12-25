import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Everything that writes or reads a draft or a waiting message, against
/// every point at which the account's removal can go on, with a store that
/// works or refuses to write. Whatever the case, the message is there once,
/// with its text and its files, in a window that asks for an account.
@MainActor
final class RemovalTableTests: XCTestCase {
    /// What the user does while the account is being removed.
    enum Route: String, CaseIterable {
        /// Writes in a compose window that stays open.
        case window
        /// Writes in a compose window and closes it.
        case closedWindow
        /// Opens a saved draft, writes in it and closes it.
        case savedDraft
        /// Writes in a quick reply's box that stays open.
        case quickReply
        /// Writes in a quick reply and goes to another conversation.
        case leftQuickReply
        /// Writes to a `mailto:` link and closes the window.
        case mailto
        /// Edit in the Outbox.
        case edit
        /// Cancel in the Outbox.
        case cancel
        /// Undo on the bar after Send.
        case undoSend
        /// Undo in the row of the message in its conversation.
        case undoInRow
        /// Undo after Send Later.
        case undoScheduled
        /// Send in a compose window.
        case send
        /// Send in a quick reply.
        case sendQuickReply
        /// Send Later in a compose window.
        case schedule

        /// The core's method that writes, which is held.
        var call: String {
            switch self {
            case .window, .closedWindow, .savedDraft, .quickReply, .leftQuickReply, .mailto: return "saveDraft"
            case .edit, .cancel, .undoSend, .undoInRow, .undoScheduled: return "outgoingToDraft"
            case .send, .sendQuickReply: return "send"
            case .schedule: return "sendScheduled"
            }
        }

        /// What the message says.
        var text: String {
            switch self {
            case .edit, .cancel: return "Body of Waiting"
            case .window, .closedWindow, .savedDraft, .quickReply, .leftQuickReply, .mailto, .undoSend, .undoInRow, .undoScheduled,
                .send, .sendQuickReply, .schedule:
                return "Words of mine"
            }
        }
    }

    /// When the core deletes the account.
    enum Point: String, CaseIterable {
        /// Before the user does it; the app has not heard yet.
        case beforeIt
        /// After the user did it, and before that reaches the store.
        case beforeTheWrite
        /// After the store was written, and before the app hears of that.
        case beforeTheAnswer
        /// After the app has heard.
        case afterIt
    }

    /// An app whose account 1 is being removed.
    struct Rig {
        let service: FakeMailService
        let model: AppModel
        /// The removal, held before it deletes anything.
        let removal: Task<RemovalOutcome, Never>
        /// The saved draft that was there before.
        let savedID: Int64
    }

    /// Accounts 1 "Work" (inbox 10 with the open conversation 1 to 3, the
    /// waiting message 30 and one saved draft) and 2 "Personal", what the
    /// route needs from before, and the removal of the first confirmed and held.
    ///
    /// - Parameter route: The route.
    /// - Returns: The rig.
    private func start(_ route: Route) async throws -> Rig {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        var savedID: Int64 = 0
        switch route {
        case .edit, .cancel:
            service.addOutboxEntry(
                id: 30, accountID: 1, subject: "Waiting", to: [Person(name: "Ann", email: "ann@example.com")],
                notBefore: Int64(Date().timeIntervalSince1970) + 3600, attachments: ["notes.txt"])
        case .savedDraft:
            let editor: ComposeModel = write(in: model)
            await model.compose.closeWindow(editor)
            savedID = try XCTUnwrap(editor.savedDraftID)
        case .undoSend, .undoInRow:
            let sent: Int64? = await write(in: model).send()
            XCTAssertNotNil(sent)
        case .undoScheduled:
            let sent: Int64? = await write(in: model).send(at: Date().addingTimeInterval(3600))
            XCTAssertNotNil(sent)
        case .quickReply, .leftQuickReply, .sendQuickReply:
            // Its box is open, with nothing in it.
            await model.perform(.reply)
        case .window, .closedWindow, .mailto, .send, .schedule:
            break
        }
        await model.queuedRefreshTask?.value
        await model.outbox.refresh()
        await model.refreshDrafts()
        model.askToRemove(1)
        XCTAssertNil(model.settings.removalRequest?.draftsText)
        service.holdRemoval()
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval() }
        try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
        _ = model.compose.takePendingOpen()
        service.noteStates()
        return Rig(service: service, model: model, removal: removal, savedID: savedID)
    }

    /// Write a message with a file, from account 1, in a compose window.
    ///
    /// - Parameter model: The app.
    /// - Returns: The editor.
    @discardableResult
    private func write(in model: AppModel) -> ComposeModel {
        let editor: ComposeModel = model.makeComposeModel(
            ComposeDraft(accountID: 1, to: "ann@example.com", subject: "Late", markdown: ""), focus: .to)
        model.compose.open(editor)
        fill(editor)
        return editor
    }

    /// Type the text and add the file.
    ///
    /// - Parameter editor: The editor.
    private func fill(_ editor: ComposeModel) {
        editor.setMarkdown("Words of mine")
        editor.attach([IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))])
    }

    /// Write in the open quick reply of the shown conversation.
    ///
    /// - Parameter model: The app.
    /// - Returns: The box.
    private func writeQuickReply(in model: AppModel) throws -> QuickReplyModel {
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Words of mine")
        quick.compose.attach([IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))])
        return quick
    }

    /// Do what the user does.
    ///
    /// - Parameters:
    ///   - route: The route.
    ///   - rig: The app.
    private func act(_ route: Route, in rig: Rig) async throws {
        let model: AppModel = rig.model
        switch route {
        case .window:
            await write(in: model).saveNow()
        case .closedWindow:
            await model.compose.closeWindow(write(in: model))
        case .savedDraft:
            await model.openSavedDraft(rig.savedID)
            if let editor = model.compose.models.values.first {
                editor.setMarkdown("Words of mine, and more")
                await model.compose.closeWindow(editor)
            }
        case .quickReply:
            await (try writeQuickReply(in: model)).compose.saveNow()
        case .leftQuickReply:
            let quick: QuickReplyModel = try writeQuickReply(in: model)
            model.reader.dropQuickReply()
            await quick.compose.closeFinished()
        case .mailto:
            model.compose(mailto: MailtoLink(to: ["ann@example.com"], subject: "Hi"))
            let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            fill(editor)
            await model.compose.closeWindow(editor)
        case .edit:
            await model.editOutgoing(30)
        case .cancel:
            await model.cancelOutgoing(30)
        case .undoSend, .undoScheduled:
            await model.undoFromBar()
        case .undoInRow:
            await model.startUndoOutgoing(try XCTUnwrap(rig.model.outbox.entries.first?.id)).value
        case .send:
            await write(in: model).send()
        case .sendQuickReply:
            await (try writeQuickReply(in: model)).compose.send()
        case .schedule:
            await write(in: model).send(at: Date().addingTimeInterval(3600))
        }
    }

    /// Whether nothing on screen showed the message when the removal ended,
    /// so that a window has to open.
    ///
    /// - Parameters:
    ///   - route: The route.
    ///   - rig: The app.
    /// - Returns: `false` for an editor that stayed open.
    private func needsWindow(_ route: Route, in rig: Rig) -> Bool {
        switch route {
        case .window:
            return false
        case .send, .schedule:
            return !rig.service.outboxWasEmpty
        case .closedWindow, .savedDraft, .quickReply, .leftQuickReply, .mailto, .edit, .cancel, .undoSend, .undoInRow, .undoScheduled,
            .sendQuickReply:
            return true
        }
    }

    /// Run one case of the table to the end of the removal.
    ///
    /// - Parameters:
    ///   - route: What the user does.
    ///   - point: When the core deletes.
    ///   - fails: Whether the store refuses to write.
    /// - Returns: The app afterwards; the store writes again.
    func run(_ route: Route, _ point: Point, fails: Bool) async throws -> Rig {
        let rig: Rig = try await start(route)
        let service: FakeMailService = rig.service
        if fails {
            let full: RimuError = RimuError.Storage(message: "disk full")
            service.failSave(with: full)
            service.failSend(with: full)
            service.failKeep(with: full)
            service.takeBackError = full
        }
        let isDeleted: @MainActor () -> Bool = { service.removedAccounts == [1] }
        switch point {
        case .beforeIt:
            service.hold("removeAccount", .after)
            service.releaseRemoval()
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            try await act(route, in: rig)
            service.letGo()
        case .beforeTheWrite, .beforeTheAnswer:
            service.hold(route.call, point == .beforeTheWrite ? .before : .after)
            let action: Task<Void, Error> = Task { try await self.act(route, in: rig) }
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            service.releaseRemoval()
            try await QuickReplyFixtures.waitUntil(isDeleted)
            // The app goes on as far as it can without that answer.
            try await Task.sleep(for: .milliseconds(40))
            service.letGo()
            try await action.value
        case .afterIt:
            try await act(route, in: rig)
            service.releaseRemoval()
        }
        let outcome: RemovalOutcome = await rig.removal.value
        XCTAssertEqual(outcome, .removed)
        await rig.model.queuedRefreshTask?.value
        service.failSave(with: nil)
        service.failSend(with: nil)
        service.failKeep(with: nil)
        service.takeBackError = nil
        return rig
    }

    /// The table.
    func testNothingIsLost() async throws {
        for route in Route.allCases {
            for point in Point.allCases {
                for fails in [false, true] {
                    let name: String = "\(route.rawValue), \(point.rawValue), \(fails ? "fails" : "works")"
                    let rig: Rig = try await run(route, point, fails: fails)
                    let (service, model) = (rig.service, rig.model)
                    if route == .savedDraft, point == .beforeIt {
                        // It was deleted with the account, as confirmed, before it was opened.
                        XCTAssertTrue(model.compose.models.isEmpty, name)
                        XCTAssertEqual(try service.drafts().count, 0, name)
                        continue
                    }
                    XCTAssertEqual(try service.drafts().count, 0, name)
                    XCTAssertEqual(try service.waitingOutbox().count, 0, name)
                    XCTAssertEqual(model.compose.models.count, 1, name)
                    XCTAssertNil(model.reader.quickReply, name)
                    guard let editor = model.compose.models.values.first else {
                        continue
                    }
                    let opened: [UUID] = model.compose.takePendingOpen()
                    XCTAssertFalse(model.compose.isKept(editor.id), name)
                    if needsWindow(route, in: rig) {
                        XCTAssertEqual(opened, [editor.id], name)
                    }
                    XCTAssertEqual(editor.phase, .editing, name)
                    XCTAssertTrue(editor.draft.markdown.contains(route.text), "\(name): \(editor.draft.markdown)")
                    XCTAssertEqual(editor.draft.attachments.map(\.filename), ["notes.txt"], name)
                    XCTAssertNil(editor.currentFrom, name)
                    XCTAssertNil(editor.sendError, name)
                    XCTAssertTrue(editor.holdsUnsaved, name)
                    XCTAssertNil(model.undo.offer, name)
                    XCTAssertFalse(model.notice?.contains("no draft") ?? false, "\(name): \(model.notice ?? "")")
                    XCTAssertNotEqual(model.notice, AppModel.alreadyOnItsWay, name)
                    let left: [LeftDraft] = try service.leftDrafts()
                    XCTAssertLessThanOrEqual(left.count, 1, name)
                    if !fails {
                        // The core has all of it by now.
                        XCTAssertEqual(left.first?.draft.markdown, editor.draft.markdown, name)
                        XCTAssertEqual(left.first?.draft.attachments.map(\.filename), ["notes.txt"], name)
                    }
                    // It goes on as any draft.
                    editor.chooseFrom(accountID: 2, email: "personal@example.com")
                    await model.compose.closeWindow(editor)
                    let saved: DraftInfo? = try service.drafts().first.flatMap { service.savedDraft($0.id) }
                    XCTAssertEqual(saved?.accountId, 2, name)
                    XCTAssertEqual(try service.drafts().count, 1, name)
                    XCTAssertEqual(try service.leftDrafts().count, 0, name)
                    XCTAssertTrue(saved?.markdown.contains(route.text) ?? false, name)
                    XCTAssertEqual(saved?.attachments.map(\.filename), ["notes.txt"], name)
                    XCTAssertTrue(model.compose.models.isEmpty, name)
                }
            }
        }
    }

    /// A saved draft that is being opened when it goes with its account: it
    /// was read, so it stays in the window.
    func testADraftBeingOpened() async throws {
        let rig: Rig = try await start(.savedDraft)
        rig.service.hold("loadDraft", .after)
        let opening: Task<Void, Never> = Task { await rig.model.openSavedDraft(rig.savedID) }
        try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
        rig.service.releaseRemoval()
        try await QuickReplyFixtures.waitUntil { rig.service.removedAccounts == [1] }
        try await Task.sleep(for: .milliseconds(40))
        rig.service.letGo()
        await opening.value
        _ = await rig.removal.value
        let editor: ComposeModel = try XCTUnwrap(rig.model.compose.models.values.first)
        XCTAssertNil(editor.currentFrom)
        XCTAssertTrue(editor.holdsUnsaved)
        XCTAssertNil(rig.model.notice)
    }

    /// What the app reads again after Cancel took a message out of the Outbox.
    private enum Reading: String, CaseIterable {
        /// The Outbox.
        case outbox
        /// The list and the open conversation.
        case list
        /// The drafts.
        case drafts
    }

    /// A message that Cancel took back, whose account is removed before the
    /// lists show it: the dialog names nothing, so it comes back in a window.
    /// After a removal that fails it is a saved draft.
    func testACancelledMessageThatIsNotListedYet() async throws {
        for reading in Reading.allCases {
            for fails in [false, true] {
                let name: String = "\(reading.rawValue), \(fails ? "fails" : "works")"
                let service: FakeMailService = FakeMailService()
                for (id, label) in [(1, "Work"), (2, "Personal")] as [(Int64, String)] {
                    service.addAccount(id: id, email: "\(label.lowercased())@example.com", displayName: label)
                    service.addMailbox(id: id * 10, accountID: id, name: "INBOX", kind: .inbox)
                }
                service.addMessages([1, 2, 3], to: 10, read: true)
                service.addOutboxEntry(
                    id: 30, accountID: 1, subject: "Waiting", to: [Person(name: "Ann", email: "ann@example.com")],
                    notBefore: Int64(Date().timeIntervalSince1970) + 3600, attachments: ["notes.txt"])
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                await model.outbox.refresh()
                service.hold("outgoingToDraft", .after)
                let cancelling: Task<Void, Never> = Task { await model.cancelOutgoing(30) }
                try await QuickReplyFixtures.waitUntil { service.isHolding }
                service.letGo()
                switch reading {
                case .outbox: service.hold("waitingOutbox", .after)
                case .list: service.listHold.holdNext()
                case .drafts: service.hold("drafts", .before)
                }
                try await QuickReplyFixtures.waitUntil { service.isHolding || service.listHold.isHolding }
                model.askToRemove(1)
                XCTAssertNil(model.settings.removalRequest?.draftsText, name)
                service.failRemove(with: fails ? RimuError.Storage(message: "database is locked") : nil)
                service.holdRemoval()
                let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval() }
                try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
                service.releaseRemoval()
                try await QuickReplyFixtures.waitUntil { !service.isRemoving(1) }
                try await Task.sleep(for: .milliseconds(40))
                service.letGo()
                service.listHold.cancel()
                await cancelling.value
                let outcome: RemovalOutcome = await removal.value
                XCTAssertEqual(outcome, fails ? .failed : .removed, name)
                XCTAssertTrue(model.takenBack.isEmpty, name)
                XCTAssertEqual(try service.waitingOutbox().count, 0, name)
                if fails {
                    XCTAssertEqual(try service.drafts().map(\.accountId), [1], name)
                    XCTAssertTrue(model.compose.models.isEmpty, name)
                    continue
                }
                XCTAssertEqual(try service.drafts().count, 0, name)
                XCTAssertNil(model.undo.offer, name)
                XCTAssertEqual(model.compose.models.count, 1, name)
                let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first, name)
                XCTAssertEqual(model.compose.takePendingOpen(), [editor.id], name)
                XCTAssertTrue(editor.draft.markdown.contains("Body of Waiting"), name)
                XCTAssertEqual(editor.draft.attachments.map(\.filename), ["notes.txt"], name)
                XCTAssertNil(editor.currentFrom, name)
                XCTAssertTrue(editor.holdsUnsaved, name)
            }
        }
    }

    /// What nobody touches in the Outbox: it comes back when it was surely
    /// not sent, and is named in the Activity log when the server may have it.
    func testTheOutbox() async throws {
        let rig: Rig = try await start(.cancel)
        let ann: [Person] = [Person(name: "Ann", email: "ann@example.com")]
        rig.service.addOutboxEntry(id: 31, accountID: 1, subject: "Refused", to: ann, status: .failed, error: "No such user")
        rig.service.addOutboxEntry(id: 32, accountID: 1, subject: "On its way", to: ann, status: .sending)
        rig.service.addOutboxEntry(
            id: 33, accountID: 1, subject: "Doubtful", to: ann, status: .failed,
            error: "May have been delivered; check Sent before retrying. No answer.")
        rig.service.addOutboxEntry(id: 34, accountID: 1, subject: "Sent", to: ann, status: .sent)
        rig.service.addOutboxEntry(id: 35, accountID: 2, subject: "Another account's", to: ann)
        rig.service.releaseRemoval()
        _ = await rig.removal.value
        XCTAssertEqual(rig.model.compose.models.values.map(\.draft.subject).sorted(), ["Refused", "Waiting"])
        XCTAssertEqual(rig.model.compose.takePendingOpen().count, 2)
        XCTAssertEqual(try rig.service.waitingOutbox().map(\.id), [35])
        XCTAssertEqual(rig.model.outbox.entries.map(\.id), [35])
        let entry: ActivityEntry = try XCTUnwrap(rig.model.activity.entries.first { $0.text.hasPrefix("Couldn't send") })
        XCTAssertEqual(entry.text, "Couldn't send 2 messages")
        let detail: String = entry.detail?.message ?? ""
        XCTAssertTrue(detail.contains("On its way: May have") && detail.contains("Doubtful: May have"), detail)
    }

    /// A removal that fails leaves the messages where they are.
    func testAFailedRemoval() async throws {
        for route in [Route.send, .schedule, .cancel, .leftQuickReply] {
            let rig: Rig = try await start(route)
            rig.service.failRemove(with: RimuError.Storage(message: "database is locked"))
            rig.service.hold(route.call, .after)
            let action: Task<Void, Error> = Task { try await self.act(route, in: rig) }
            try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
            rig.service.releaseRemoval()
            let outcome: RemovalOutcome = await rig.removal.value
            XCTAssertEqual(outcome, .failed)
            rig.service.letGo()
            try await action.value
            let stored: Int = try rig.service.waitingOutbox().count + rig.service.drafts().count
            XCTAssertEqual(stored, 1, route.rawValue)
            XCTAssertTrue(rig.model.settings.namedDrafts.written(for: 1).isEmpty)
            XCTAssertTrue(rig.model.compose.models.values.allSatisfy { $0.phase != .editing }, route.rawValue)
        }
    }

    /// A draft the dialog named and that is sent while the removal runs comes
    /// back in its window without an account, whatever the answer was: sending
    /// it was decided later. It makes no difference whether it was changed
    /// since, when the core deletes the account, or that the send fails for that.
    func testANamedDraftThatIsSent() async throws {
        for (keeps, changes) in [(false, false), (false, true), (true, false), (true, true)] {
            for point in Point.allCases {
                let name: String = "keeps: \(keeps), changes: \(changes), \(point.rawValue)"
                let service: FakeMailService = FakeMailService()
                for (id, label) in [(1, "Work"), (2, "Personal")] as [(Int64, String)] {
                    service.addAccount(id: id, email: "\(label.lowercased())@example.com", displayName: label)
                    service.addMailbox(id: id * 10, accountID: id, name: "INBOX", kind: .inbox)
                }
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                let editor: ComposeModel = write(in: model)
                await editor.saveNow()
                model.askToRemove(1)
                XCTAssertNotNil(model.settings.removalRequest?.draftsText, name)
                service.holdRemoval()
                let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: keeps) }
                try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
                _ = model.compose.takePendingOpen()
                if changes {
                    editor.setMarkdown("Words of mine, revised")
                }
                switch point {
                case .beforeIt:
                    service.hold("removeAccount", .after)
                    service.releaseRemoval()
                    try await QuickReplyFixtures.waitUntil { service.isHolding }
                    let sent: Int64? = await editor.send()
                    XCTAssertNil(sent, name)
                    service.letGo()
                case .beforeTheWrite, .beforeTheAnswer:
                    service.hold("send", point == .beforeTheWrite ? .before : .after)
                    let sending: Task<Int64?, Never> = Task { await editor.send() }
                    try await QuickReplyFixtures.waitUntil { service.isHolding }
                    service.releaseRemoval()
                    try await QuickReplyFixtures.waitUntil { service.removedAccounts == [1] }
                    try await Task.sleep(for: .milliseconds(40))
                    service.letGo()
                    _ = await sending.value
                case .afterIt:
                    let sent: Int64? = await editor.send()
                    XCTAssertNotNil(sent, name)
                    service.releaseRemoval()
                }
                let outcome: RemovalOutcome = await removal.value
                XCTAssertEqual(outcome, .removed, name)
                XCTAssertEqual(try service.waitingOutbox().count, 0, name)
                XCTAssertEqual(try service.drafts().count, 0, name)
                XCTAssertNil(model.undo.offer, name)
                XCTAssertEqual(model.compose.models.values.map(\.id), [editor.id], name)
                XCTAssertFalse(model.compose.isKept(editor.id), name)
                XCTAssertEqual(editor.phase, .editing, name)
                XCTAssertFalse(editor.isDiscarded, name)
                XCTAssertNil(editor.currentFrom, name)
                XCTAssertTrue(editor.holdsUnsaved, name)
                XCTAssertTrue(editor.draft.markdown.contains(changes ? "Words of mine, revised" : "Words of mine"), name)
                XCTAssertEqual(editor.draft.attachments.map(\.filename), ["notes.txt"], name)
                editor.chooseFrom(accountID: 2, email: "personal@example.com")
                await model.compose.closeWindow(editor)
                XCTAssertEqual(try service.drafts().map(\.accountId), [2], name)
            }
        }
    }

    /// A draft whose Send is still being checked when the dialog is answered
    /// is not the answer's to decide.
    func testANamedDraftWhoseSendIsBeingChecked() async throws {
        for keeps in [false, true] {
            let service: FakeMailService = FakeMailService()
            for (id, label) in [(1, "Work"), (2, "Personal")] as [(Int64, String)] {
                service.addAccount(id: id, email: "\(label.lowercased())@example.com", displayName: label)
                service.addMailbox(id: id * 10, accountID: id, name: "INBOX", kind: .inbox)
            }
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let editor: ComposeModel = write(in: model)
            await editor.saveNow()
            model.askToRemove(1)
            editor.beginWork(.sending)
            service.holdRemoval()
            let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: keeps) }
            try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
            XCTAssertTrue(model.settings.namedDrafts.answered(for: 1).isEmpty)
            service.releaseRemoval()
            try await QuickReplyFixtures.waitUntil { service.removedAccounts == [1] }
            editor.endWork(.sending)
            _ = await removal.value
            XCTAssertEqual(model.compose.models.values.map(\.id), [editor.id])
            XCTAssertFalse(editor.isDiscarded)
            XCTAssertNil(editor.currentFrom)
            XCTAssertTrue(editor.holdsUnsaved)
        }
    }

    /// The same for Undo of Cancel, which queues the named draft again: also
    /// when the core has deleted the account by then and refuses.
    func testANamedDraftThatIsQueuedAgain() async throws {
        for keeps in [false, true] {
            for refuses in [false, true] {
                let name: String = "keeps: \(keeps), refuses: \(refuses)"
                let service: FakeMailService = FakeMailService()
                for (id, label) in [(1, "Work"), (2, "Personal")] as [(Int64, String)] {
                    service.addAccount(id: id, email: "\(label.lowercased())@example.com", displayName: label)
                    service.addMailbox(id: id * 10, accountID: id, name: "INBOX", kind: .inbox)
                }
                service.addOutboxEntry(
                    id: 30, accountID: 1, subject: "Waiting", to: [Person(name: "Ann", email: "ann@example.com")],
                    notBefore: Int64(Date().timeIntervalSince1970) + 3600, attachments: ["notes.txt"])
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                await model.outbox.refresh()
                await model.cancelOutgoing(30)
                await model.openSavedDraft(try XCTUnwrap(try service.drafts().first?.id))
                model.askToRemove(1)
                XCTAssertNotNil(model.settings.removalRequest?.draftsText, name)
                service.holdRemoval()
                let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: keeps) }
                try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
                if refuses {
                    service.hold("removeAccount", .after)
                    service.releaseRemoval()
                    try await QuickReplyFixtures.waitUntil { service.isHolding }
                    await model.undoFromBar()
                    service.letGo()
                } else {
                    await model.undoFromBar()
                    XCTAssertEqual(try service.waitingOutbox().count, 1, name)
                    service.releaseRemoval()
                }
                _ = await removal.value
                XCTAssertEqual(try service.waitingOutbox().count + service.drafts().count, 0, name)
                XCTAssertEqual(model.compose.models.count, 1, name)
                let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first, name)
                XCTAssertFalse(model.compose.isKept(editor.id), name)
                XCTAssertTrue(editor.draft.markdown.contains("Body of Waiting"), name)
                XCTAssertEqual(editor.draft.attachments.map(\.filename), ["notes.txt"], name)
                XCTAssertNil(editor.currentFrom, name)
                XCTAssertTrue(editor.holdsUnsaved, name)
            }
        }
    }

    /// A draft given another account by hand whose save fails is shown when
    /// its old copy goes, whatever the dialog was answered, with that account
    /// and the error.
    func testADraftThatCouldNotBeSavedInItsNewAccount() async throws {
        for keeps in [false, true] {
            let service: FakeMailService = FakeMailService()
            for (id, name) in [(1, "Work"), (2, "Personal"), (3, "Club")] as [(Int64, String)] {
                service.addAccount(id: id, email: "\(name.lowercased())@example.com", displayName: name)
                service.addMailbox(id: id * 10, accountID: id, name: "INBOX", kind: .inbox)
            }
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let editor: ComposeModel = write(in: model)
            await editor.saveNow()
            model.askToRemove(1)
            service.holdRemoval()
            let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: keeps) }
            try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
            editor.chooseFrom(accountID: 3, email: "club@example.com")
            editor.setSubject("Changed")
            service.failSave(with: RimuError.Storage(message: "disk full"))
            await model.compose.closeWindow(editor)
            _ = model.compose.takePendingOpen()
            service.releaseRemoval()
            _ = await removal.value
            XCTAssertEqual(model.compose.takePendingOpen(), [editor.id], "keeps: \(keeps)")
            XCTAssertEqual(editor.currentFrom?.email, "club@example.com")
            XCTAssertEqual(editor.draft.subject, "Changed")
            XCTAssertTrue(editor.saveError?.contains("disk full") ?? false)
            service.failSave(with: nil)
            await model.compose.closeWindow(editor)
            XCTAssertEqual(try service.drafts().map(\.accountId), [3])
        }
    }
}
