import XCTest

@testable import RimuCore
@testable import RimuUI

/// Undo of Cancel ("Moved to Drafts") while the draft is open in an
/// editor, after the review at 3a6d300: the edit an editor holds is
/// what is queued, whichever kind of editor it is; a save that fails
/// stops Undo; an editor is done once its draft is queued; and the
/// account that delivers is the one the message belongs to.
@MainActor
final class UndoOfCancelEditorsTests: XCTestCase {
    /// The conversation of the fixture.
    private let threadID: Int64 = 100

    /// Queue a reply to message 3 from the quick reply and cancel it.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    ///   - text: What is typed in the reply; `nil` types nothing.
    /// - Returns: The saved draft the cancelled reply became.
    private func cancelledReply(
        _ service: FakeMailService, _ model: AppModel, text: String? = "Original reply"
    ) async throws -> Int64 {
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        if let text {
            quick.setUserText(text)
        }
        await model.sendQuickReply()
        let outboxID: Int64 = try XCTUnwrap(try service.outbox(accountId: 1).first?.id)
        await model.outbox.refresh()
        // The undo of the send itself is not what is tested.
        model.undo.dismiss()
        await model.cancelOutgoing(outboxID)
        guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
            XCTFail("no undo offer")
            return 0
        }
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
        return draftID
    }

    /// The text of the one message in the fake's Outbox.
    ///
    /// - Parameter service: The fake.
    /// - Returns: Its Markdown.
    private func onlyQueuedText(_ service: FakeMailService) throws -> String {
        let queued: [OutboxEntry] = try service.outbox(accountId: 1) + (try service.outbox(accountId: 2))
        XCTAssertEqual(queued.count, 1)
        return try XCTUnwrap(service.sentDrafts.last).markdown
    }

    /// The quick reply restores the cancelled draft; text typed there
    /// and not saved yet is queued by Undo, and the box is done.
    func testUndoQueuesAQuickReplyEditNotSavedYet() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(quick.compose.savedDraftID, draftID)
        XCTAssertFalse(model.compose.models.values.contains { $0 === quick.compose }, "the box has no window")
        quick.setUserText("Updated reply")

        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        XCTAssertNil(service.savedDraft(draftID), "the draft is the message now")
        XCTAssertFalse(quick.isEditing, "the box is done")
        XCTAssertNil(model.notice)
    }

    /// The same when the reader moved on and the box is closing, its
    /// last save not started yet.
    func testUndoQueuesTheEditOfAQuickReplyThatIsClosing() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Updated reply")

        // As navigating to another conversation does.
        model.reader.dropQuickReply()
        XCTAssertNil(model.reader.quickReply)
        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        try await QuickReplyFixtures.waitUntil { service.savedDraft(draftID) == nil }
        XCTAssertEqual(service.savedDraftCount, 0, "the closing box saved no second draft")
    }

    /// A save that fails stops Undo: nothing is queued, the saved draft
    /// and the edit stay, and the offer is back. Once the save works,
    /// Undo queues the edit, once.
    func testUndoQueuesNothingWhenTheEditCannotBeSaved() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        let before: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))
        window.setMarkdown("Updated reply")

        service.failSave(with: RimuError.Storage(message: "disk full"))
        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "nothing is queued")
        XCTAssertEqual(service.savedDraft(draftID), before, "the saved draft is as it was")
        XCTAssertEqual(window.phase, .editing)
        XCTAssertEqual(window.draft.markdown, "Updated reply")
        XCTAssertNotNil(window.saveError)
        XCTAssertEqual(model.notice, window.saveError)
        guard case .outgoingCancelled(let offered, _) = model.undo.offer?.kind else {
            return XCTFail("the offer is not back")
        }
        XCTAssertEqual(offered, draftID)

        service.failSave(with: nil)
        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        XCTAssertNil(window.saveError)
        XCTAssertNil(service.savedDraft(draftID))
    }

    /// A window open on the draft when Undo queues it is done: Send in
    /// it queues no second copy, and it saves no second draft.
    func testAnEditorLeftOpenCannotQueueTheMessageAgain() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setMarkdown("Updated reply")

        await model.perform(.undo)
        let queued: Int64 = try XCTUnwrap(try service.outbox(accountId: 1).first?.id)
        XCTAssertEqual(window.phase, .sent(outboxID: queued), "the window closes")
        XCTAssertNil(window.savedDraftID)
        XCTAssertNil(model.compose.model(for: window.id))
        let again: Int64? = await window.send()
        XCTAssertNil(again)
        window.setMarkdown("Typed after")
        await window.windowDidClose()
        XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "one copy")
        XCTAssertEqual(service.savedDraftCount, 0, "no draft comes back")
        XCTAssertTrue(try onlyQueuedText(service).contains("Updated reply"))
    }

    /// Send pressed while Undo is queuing the draft does nothing.
    func testSendDuringUndoQueuesNothingMore() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setMarkdown("Updated reply")

        let undoing: Task<Void, Never> = Task { @MainActor in await model.perform(.undo) }
        let sending: Task<Int64?, Never> = Task { @MainActor in await window.send() }
        await undoing.value
        _ = await sending.value
        XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "one copy")
        XCTAssertEqual(service.savedDraftCount, 0)
    }

    /// The draft was moved to another account between Cancel and Undo:
    /// the message is queued for that account, and that account is the
    /// one whose delivery is scheduled.
    func testUndoSchedulesTheAccountTheMessageBelongsTo() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addAccount(id: 2, email: "second@example.com", signature: "")
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setAccount(2)

        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
        let queued: Int64 = try XCTUnwrap(try service.outbox(accountId: 2).first?.id)
        // (The first send's own timer, for account 1, is not this message's.)
        let timers: [DeliveryCoordinator.Timer] = model.delivery.pending.filter {
            if case .send(let outboxID, _) = $0 { return outboxID == queued }
            return false
        }
        XCTAssertEqual(timers, [.send(outboxID: queued, accountID: 2)])
    }

    // MARK: Review of the fourteenth reply

    /// Close an editor as its view does and let go of it.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - window: The editor of a compose window.
    private func closeWindow(_ model: AppModel, _ window: ComposeModel) async {
        await window.windowDidClose()
        model.compose.windowClosed(window.id)
    }

    /// The saved draft that the only "Moved to Drafts" offer is for.
    ///
    /// - Parameter model: The app.
    /// - Returns: The draft id, or `nil` without such an offer.
    private func offeredDraft(_ model: AppModel) -> Int64? {
        guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
            return nil
        }
        return draftID
    }

    /// A window whose last save failed is closed before Undo: the edit
    /// stays with the app, so Undo queues nothing while it cannot be
    /// saved, and only the edit once it can.
    func testUndoAfterAWindowFailedToSaveOnCloseQueuesNoOlderText() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        service.failSave(with: RimuError.Storage(message: "disk full"))
        try await { @MainActor in
            let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
            window.setMarkdown("Updated reply")
            await closeWindow(model, window)
        }()

        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "nothing is queued")
        XCTAssertNotNil(service.savedDraft(draftID), "the draft stays")
        XCTAssertEqual(offeredDraft(model), draftID, "the offer is back")
        XCTAssertNotNil(model.notice)

        service.failSave(with: nil)
        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        XCTAssertFalse(model.compose.models.values.contains { $0.draft.markdown.contains("Updated reply") }, "the kept editor is gone")
        XCTAssertEqual(service.savedDraftCount, 0)
    }

    /// The same for a quick reply the reader left with a save that failed.
    func testUndoAfterAQuickReplyFailedToSaveOnCloseQueuesNoOlderText() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        service.failSave(with: RimuError.Storage(message: "disk full"))
        try await { @MainActor in
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("Updated reply")
            model.reader.dropQuickReply()
            let editor: ComposeModel = quick.compose
            try await QuickReplyFixtures.waitUntil { editor.saveError != nil }
        }()
        // The closing task has ended and the test holds no editor.
        try await Task.sleep(for: .milliseconds(50))

        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "nothing is queued")
        XCTAssertNotNil(service.savedDraft(draftID), "the draft stays")
        XCTAssertEqual(offeredDraft(model), draftID, "the offer is back")

        service.failSave(with: nil)
        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        XCTAssertEqual(service.savedDraftCount, 0)
    }

    /// A window that failed to save on close comes back with its text
    /// when the draft is opened again.
    func testAnEditThatCouldNotBeSavedComesBackWhenTheDraftIsOpened() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setMarkdown("Updated reply")
        service.failSave(with: RimuError.Storage(message: "disk full"))
        await closeWindow(model, window)
        service.failSave(with: nil)

        await model.openSavedDraft(draftID)
        let editors: [ComposeModel] = model.compose.models.values.filter { $0.savedDraftID == draftID }
        XCTAssertEqual(editors.count, 1)
        XCTAssertTrue(editors.first === window)
        XCTAssertTrue(model.compose.pendingOpen.contains(window.id))
        // Saved and closed, it is forgotten.
        await closeWindow(model, window)
        XCTAssertNil(model.compose.model(for: window.id))
        XCTAssertEqual(service.savedDraft(draftID)?.markdown, "Updated reply")
    }

    /// A saved draft has one editor. Opened from Drafts while the quick
    /// reply holds it, the box's editor moves into a window; asked for in
    /// the conversation while a window holds it, the window comes
    /// forward. Either way Undo queues the one text there is.
    func testASavedDraftHasOneEditor() async throws {
        for windowFirst in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()
            let editor: ComposeModel
            if windowFirst {
                await model.openSavedDraft(draftID)
                editor = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
                editor.setMarkdown("Earlier Window")
                // (The box of the first send is still there, sent.)
                await model.openQuickReply(nil)
                XCTAssertNotEqual(model.reader.quickReply?.isEditing, true, "no second editor in the box")
                await model.openQuickReply(.reply, to: 3)
                XCTAssertNotEqual(model.reader.quickReply?.isEditing, true, "no second editor in the box")
            } else {
                await model.openQuickReply(nil)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                quick.setUserText("Earlier Quick")
                editor = quick.compose
                await model.openSavedDraft(draftID)
                XCTAssertNil(model.reader.quickReply, "the box gave its editor to the window")
                XCTAssertTrue(editor.draft.markdown.contains("Earlier Quick"))
            }
            XCTAssertEqual(model.compose.editors(ofDraft: draftID).count, 1, "\(windowFirst)")
            XCTAssertTrue(model.compose.model(for: editor.id) === editor)
            XCTAssertTrue(model.compose.pendingOpen.contains(editor.id))
            editor.setMarkdown("Latest text")

            await model.perform(.undo)
            XCTAssertEqual(try onlyQueuedText(service), "Latest text", "\(windowFirst)")
            XCTAssertNil(model.notice)
        }
    }

    /// Two editors with different unsaved text on one draft (which the
    /// app no longer makes): Undo saves neither and queues nothing.
    func testUndoStopsBeforeWritingWhenTwoEditorsDisagree() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        let saved: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))
        let first: ComposeModel = model.makeComposeModel(ComposeDraft(info: saved), focus: .body, savedDraftID: draftID)
        let second: ComposeModel = model.makeComposeModel(ComposeDraft(info: saved), focus: .body, savedDraftID: draftID)
        first.setMarkdown("Earlier")
        second.setMarkdown("Latest")

        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
        XCTAssertEqual(service.savedDraft(draftID), saved, "neither was written")
        XCTAssertEqual([first.phase, second.phase], [.editing, .editing])
        XCTAssertEqual(offeredDraft(model), draftID)
        XCTAssertNotNil(model.notice)
    }

    /// While Undo waits for the box to save, the draft is not opened in
    /// a window: there is one message, and no editor left to send it
    /// again from.
    func testADraftBeingQueuedIsNotOpened() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Updated reply")

        service.saveDelay = 0.3
        let undoing: Task<Void, Never> = Task { @MainActor in await model.perform(.undo) }
        try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }
        await model.openSavedDraft(draftID)
        XCTAssertFalse(model.compose.models.values.contains { $0.savedDraftID == draftID }, "no window while the draft is queued")
        XCTAssertTrue(model.compose.pendingOpen.isEmpty)
        await model.openQuickReply(.reply, to: 3)
        XCTAssertEqual(model.compose.editors(ofDraft: draftID).count, 1, "no second editor")
        await undoing.value
        service.saveDelay = 0
        XCTAssertFalse(model.compose.isQueueing(draftID))

        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        for editor in model.compose.models.values {
            XCTAssertNotEqual(editor.savedDraftID, draftID)
        }
        let again: Int64? = await quick.compose.send()
        XCTAssertNil(again)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "one copy")
    }

    /// The same when the save fails: nothing is queued, and afterwards
    /// the draft opens with the edit and can be changed.
    func testADraftThatCouldNotBeQueuedStaysEditable() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Updated reply")

        service.saveDelay = 0.3
        service.failSave(with: RimuError.Storage(message: "disk full"))
        let undoing: Task<Void, Never> = Task { @MainActor in await model.perform(.undo) }
        try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }
        await model.openSavedDraft(draftID)
        XCTAssertFalse(model.compose.models.values.contains { $0.savedDraftID == draftID })
        await undoing.value
        service.saveDelay = 0
        service.failSave(with: nil)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
        XCTAssertEqual(offeredDraft(model), draftID)

        await model.openSavedDraft(draftID)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        XCTAssertTrue(editor === quick.compose)
        XCTAssertEqual(editor.phase, .editing)
        XCTAssertTrue(editor.draft.markdown.contains("Updated reply"))
    }

    // MARK: Review of the fifteenth reply

    /// How a draft is opened in the tests below.
    private enum Opening: CaseIterable {
        /// From the Drafts list, in a compose window.
        case fromDrafts
        /// In the conversation, in the quick reply.
        case inQuickReply
    }

    /// Open the cancelled draft one of the two ways.
    ///
    /// - Parameters:
    ///   - opening: Which way.
    ///   - draftID: The saved draft.
    ///   - model: The app.
    private func open(_ opening: Opening, _ draftID: Int64, in model: AppModel) async {
        switch opening {
        case .fromDrafts:
            await model.openSavedDraft(draftID)
        case .inQuickReply:
            await model.openQuickReply(nil)
        }
    }

    /// Whether any editor the app shows holds the saved draft.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft.
    ///   - model: The app.
    /// - Returns: `true` for a compose window or an editable quick reply on it.
    private func isOpen(_ draftID: Int64, in model: AppModel) -> Bool {
        model.compose.models.values.contains { $0.savedDraftID == draftID }
            || (model.reader.quickReply?.isEditing == true && model.reader.quickReply?.compose.savedDraftID == draftID)
    }

    /// A read of the draft that began before Undo and returns after Undo
    /// queued it opens nothing: the draft it read is the queued message.
    func testAReadThatReturnsAfterUndoOpensNothing() async throws {
        for opening in Opening.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()

            service.loadDelay = 0.4
            let opened: Task<Void, Never> = Task { @MainActor in await self.open(opening, draftID, in: model) }
            try await Task.sleep(for: .milliseconds(80))
            // The read holds the draft now; Undo's own read does not wait.
            service.loadDelay = 0
            await model.perform(.undo)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "\(opening)")
            await opened.value

            XCTAssertFalse(isOpen(draftID, in: model), "\(opening)")
            XCTAssertFalse(model.compose.models.values.contains { $0.draft.markdown.contains("Original reply") && $0.phase == .editing })
            if let box = model.reader.quickReply, box.isEditing {
                // A new reply, with nothing of the queued one.
                XCTAssertFalse(box.compose.draft.markdown.hasPrefix("Original reply"), "\(opening)")
                XCTAssertNil(box.compose.savedDraftID)
            }
            XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "\(opening): one copy")
        }
    }

    /// The same read when Undo fails: the draft is still there and opens.
    func testAReadThatReturnsAfterAFailedUndoStillOpens() async throws {
        for opening in Opening.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()

            service.loadDelay = 0.4
            let opened: Task<Void, Never> = Task { @MainActor in await self.open(opening, draftID, in: model) }
            try await Task.sleep(for: .milliseconds(80))
            service.loadDelay = 0
            service.failSend(with: RimuError.Storage(message: "disk full"))
            await model.perform(.undo)
            service.failSend(with: nil)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "\(opening)")
            await opened.value
            XCTAssertTrue(isOpen(draftID, in: model), "\(opening)")
        }
    }

    /// Where a conversation with a quick reply is shown in the tests below.
    private enum Place: CaseIterable {
        /// A conversation tab, closed with `closeActive()`.
        case tab
        /// A message window, closed with `windowClosed`.
        case window
    }

    /// Open the fixture's conversation in a tab or a message window,
    /// restore the cancelled reply in its quick reply, change it there
    /// and close the tab or window before any save. Nothing is returned,
    /// so the test holds neither the reader nor the editor afterwards.
    ///
    /// - Parameters:
    ///   - place: Tab or window.
    ///   - model: The app.
    ///   - draftID: The cancelled reply's draft.
    ///   - edit: What to do in the box.
    private func editAndClose(
        _ place: Place, _ model: AppModel, _ draftID: Int64, edit: @MainActor (QuickReplyModel) -> Void
    ) async throws {
        let reader: ReaderModel
        switch place {
        case .tab:
            await model.openInNewTab(1)
            reader = try XCTUnwrap(model.tabs.active?.reader)
        case .window:
            await model.openInWindow(1)
            let window: MailTab = try XCTUnwrap(model.messageWindows.windows.last)
            model.messageWindows.focus(window.id)
            reader = window.reader
        }
        XCTAssertTrue(model.activeReader === reader)
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply)
        XCTAssertEqual(quick.compose.savedDraftID, draftID)
        edit(quick)
        switch place {
        case .tab:
            XCTAssertTrue(model.tabs.closeActive())
        case .window:
            let id: UUID = try XCTUnwrap(model.messageWindows.windows.last?.id)
            model.messageWindows.windowClosed(id)
        }
    }

    /// Closing a conversation tab or a message window saves what its
    /// quick reply holds: Undo queues the edit, once.
    func testClosingTheConversationKeepsTheQuickReplyEdit() async throws {
        for place in Place.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()
            try await editAndClose(place, model, draftID) { $0.setUserText("Updated reply") }

            await model.perform(.undo)
            let text: String = try onlyQueuedText(service)
            XCTAssertTrue(text.contains("Updated reply"), "\(place): \(text)")
            XCTAssertFalse(text.contains("Original reply"), "\(place): \(text)")
            XCTAssertEqual(service.savedDraftCount, 0, "\(place)")
        }
    }

    /// The same when that save fails: nothing is queued until it works.
    func testClosingTheConversationWithAFailingSaveQueuesNothing() async throws {
        for place in Place.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()
            service.failSave(with: RimuError.Storage(message: "disk full"))
            try await editAndClose(place, model, draftID) { $0.setUserText("Updated reply") }
            try await QuickReplyFixtures.waitUntil { model.compose.editors(ofDraft: draftID).first?.saveError != nil }

            await model.perform(.undo)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "\(place)")
            XCTAssertEqual(offeredDraft(model), draftID, "\(place)")

            service.failSave(with: nil)
            await model.perform(.undo)
            let text: String = try onlyQueuedText(service)
            XCTAssertTrue(text.contains("Updated reply"), "\(place): \(text)")
            XCTAssertFalse(text.contains("Original reply"), "\(place): \(text)")
        }
    }

    /// The draft is opened while the box the reader left is still
    /// writing its last text: the window has that text, so a change of
    /// the subject alone does not bring the older body back.
    func testReopeningWaitsForTheLastSaveOfAClosingQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        try { @MainActor in
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("Updated reply")
        }()

        service.saveDelay = 0.35
        model.reader.dropQuickReply()
        try await Task.sleep(for: .milliseconds(85))
        await model.openSavedDraft(draftID)
        service.saveDelay = 0
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        XCTAssertTrue(window.draft.markdown.contains("Updated reply"), window.draft.markdown)
        window.setSubject("New subject")

        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        XCTAssertEqual(service.sentDrafts.last?.subject, "New subject")
    }

    /// A reply the user emptied whose draft could not be deleted: the
    /// editor keeps the draft and the error, Undo queues nothing and
    /// tries the deletion again, and the erased reply is never queued.
    func testAnErasedReplyWhoseDeletionFailedIsNeverQueued() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        let editorID: UUID = try await { @MainActor in
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("")
            XCTAssertTrue(quick.compose.isEmptiedAnswer)
            model.reader.dropQuickReply()
            let editor: ComposeModel = quick.compose
            await editor.closeFinished()
            XCTAssertEqual(editor.savedDraftID, draftID, "the draft is still the editor's")
            XCTAssertNotNil(editor.saveError)
            return editor.id
        }()
        XCTAssertNotNil(model.compose.model(for: editorID), "kept while the deletion is owed")
        XCTAssertNotNil(service.savedDraft(draftID))

        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "the old text is not queued")
        XCTAssertEqual(offeredDraft(model), draftID)
        XCTAssertNotNil(model.notice)

        service.failDelete(with: nil)
        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "the erased reply is never queued")
        XCTAssertNil(service.savedDraft(draftID), "the deletion was tried again")
        XCTAssertTrue(model.compose.editors(ofDraft: draftID).isEmpty)
        XCTAssertNil(model.compose.model(for: editorID), "the kept editor is released")
    }

    /// A compose window that failed to save on close is kept but is not
    /// where "Insert Template…" writes, until its window is back.
    func testAClosedEditorIsNotTheTemplateTarget() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        model.compose.windowBecameKey(window.id)
        XCTAssertTrue(model.templateTarget === window)
        window.setMarkdown("Updated reply")
        service.failSave(with: RimuError.Storage(message: "disk full"))
        await closeWindow(model, window)

        XCTAssertNil(model.templateTarget, "nothing visible is being written")
        XCTAssertNil(model.compose.active)
        XCTAssertNotNil(model.compose.model(for: window.id), "the edit is kept")

        await model.openSavedDraft(draftID)
        XCTAssertTrue(model.compose.pendingOpen.contains(window.id))
        model.compose.windowBecameKey(window.id)
        XCTAssertTrue(model.templateTarget === window)
        XCTAssertEqual(window.draft.markdown, "Updated reply")
    }

    // MARK: Review of the sixteenth reply

    /// Trash in a window whose saved draft cannot be deleted discards
    /// nothing: the window stays with its text and the draft's id, shows
    /// the error and no "Draft discarded" is offered. Undo of Cancel
    /// then queues the edit, and no second draft appears.
    func testAFailedTrashKeepsTheDraftAndOffersNoUndo() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setMarkdown("Updated reply")

        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await window.discard()
        XCTAssertFalse(window.isDiscarded)
        XCTAssertEqual(window.phase, .editing)
        XCTAssertEqual(window.savedDraftID, draftID)
        XCTAssertEqual(window.draft.markdown, "Updated reply")
        XCTAssertNotNil(window.saveError)
        XCTAssertEqual(offeredDraft(model), draftID, "the offer is still Undo of Cancel, not of a discard")
        XCTAssertNotNil(service.savedDraft(draftID))

        service.failDelete(with: nil)
        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated reply"), text)
        XCTAssertFalse(text.contains("Original reply"), text)
        XCTAssertEqual(service.savedDraftCount, 0, "no second draft")
    }

    /// The same Trash, then Trash again once deleting works: the draft
    /// is discarded, Undo of the discard brings the edit back as the
    /// only draft, and nothing of the older text is left to queue.
    func testTrashAfterAFailedTrashLeavesOneDraft() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setMarkdown("Updated reply")
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await window.discard()
        service.failDelete(with: nil)

        await window.discard()
        XCTAssertTrue(window.isDiscarded)
        XCTAssertNil(window.saveError)
        XCTAssertEqual(service.savedDraftCount, 0)
        guard case .draftDiscarded = model.undo.offer?.kind else {
            return XCTFail("no undo of the discard")
        }
        await model.perform(.undo)
        XCTAssertEqual(service.savedDraftCount, 1, "one draft")
        XCTAssertEqual(try service.drafts().first?.id, window.savedDraftID)
        XCTAssertEqual(try service.loadDraft(draftId: try XCTUnwrap(window.savedDraftID)).markdown, "Updated reply")
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
    }

    /// The quick reply's Trash with the same failure keeps the box.
    func testAFailedTrashKeepsTheQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Updated reply")
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await model.discardQuickReply()
        XCTAssertTrue(model.reader.quickReply === quick)
        XCTAssertTrue(quick.isEditing)
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(quick.compose.savedDraftID, draftID)
        XCTAssertNotNil(service.savedDraft(draftID))
        // The main window shows the failure where the offer was.
        XCTAssertEqual(model.errorToast, .draftNotSaved)
        guard case .draftDiscarded = model.undo.offer?.kind else {
            return
        }
        XCTFail("a discard that did not happen is offered for undo")
    }

    /// What is done in the second editor while the first one's read of
    /// the draft is still out.
    private enum Meanwhile: CaseIterable {
        /// It is closed, which saves its text.
        case closeAndSave
        /// It is sent.
        case send
    }

    /// One way of opening reads the draft and is held; the other way
    /// opens it at once, changes it and saves or sends. When the held
    /// read returns it is not used as it is: after a save the editor has
    /// the newer text, after a send there is no editor and one message.
    func testAReadHeldOverASaveOrASendIsNotUsed() async throws {
        for first in Opening.allCases {
            for meanwhile in Meanwhile.allCases {
                let name: String = "\(first), \(meanwhile)"
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                let draftID: Int64 = try await cancelledReply(service, model)
                await model.refreshDrafts()
                let second: Opening = first == .fromDrafts ? .inQuickReply : .fromDrafts

                service.loadDelay = 0.5
                let held: Task<Void, Never> = Task { @MainActor in await self.open(first, draftID, in: model) }
                try await Task.sleep(for: .milliseconds(80))
                service.loadDelay = 0
                await open(second, draftID, in: model)
                switch second {
                case .fromDrafts:
                    let window: ComposeModel = try XCTUnwrap(
                        model.compose.models.values.first { $0.savedDraftID == draftID }, name)
                    window.setMarkdown("Updated reply")
                    switch meanwhile {
                    case .closeAndSave:
                        await closeWindow(model, window)
                    case .send:
                        let sent: Int64? = await window.send()
                        XCTAssertNotNil(sent, name)
                    }
                case .inQuickReply:
                    let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                    XCTAssertEqual(quick.compose.savedDraftID, draftID, name)
                    quick.setUserText("Updated reply")
                    switch meanwhile {
                    case .closeAndSave:
                        model.reader.dropQuickReply()
                        await quick.compose.closeFinished()
                    case .send:
                        await model.sendQuickReply()
                    }
                }
                await held.value

                switch meanwhile {
                case .closeAndSave:
                    let editor: ComposeModel = try XCTUnwrap(model.editor(ofDraft: draftID), name)
                    XCTAssertTrue(editor.draft.markdown.contains("Updated reply"), "\(name): \(editor.draft.markdown)")
                    editor.setSubject("New subject")
                    await model.perform(.undo)
                    let text: String = try onlyQueuedText(service)
                    XCTAssertTrue(text.contains("Updated reply"), "\(name): \(text)")
                    XCTAssertFalse(text.contains("Original reply"), "\(name): \(text)")
                    XCTAssertEqual(service.sentDrafts.last?.subject, "New subject", name)
                case .send:
                    XCTAssertFalse(isOpen(draftID, in: model), name)
                    XCTAssertFalse(
                        model.compose.models.values.contains { $0.phase == .editing && $0.draft.markdown.contains("Original reply") },
                        name)
                    if let box = model.reader.quickReply, box.isEditing {
                        XCTAssertFalse(box.compose.draft.markdown.hasPrefix("Original reply"), name)
                    }
                    XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "\(name): one copy")
                }
            }
        }
    }

    /// A reply queued with nothing typed, cancelled and restored in the
    /// conversation without a change, is still that message: Undo
    /// queues it, as it does when nothing restored it.
    func testUndoQueuesARestoredReplyThatWasQueuedWithNothingTyped() async throws {
        for restored in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model, text: nil)
            await model.refreshDrafts()
            if restored {
                await model.openQuickReply(nil)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                XCTAssertEqual(quick.compose.savedDraftID, draftID)
                XCTAssertTrue(quick.compose.isEmptiedAnswer, "equal to a fresh reply")
                XCTAssertFalse(quick.compose.hasUnsavedEdit)
            }
            await model.perform(.undo)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "restored \(restored)")
            XCTAssertNil(service.savedDraft(draftID), "restored \(restored)")
            XCTAssertNil(model.notice)
        }
    }
}
