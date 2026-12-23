import XCTest

@testable import RimuCore
@testable import RimuUI

/// Undo of Cancel ("Moved to Drafts") while the draft is open in an
/// editor: the edit an editor holds is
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
        XCTAssertEqual(model.undo.offer?.label, window.saveError)
        XCTAssertNil(model.notice)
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

    // MARK: Failed saves, and one editor for a draft

    /// Close an editor as its view does and let go of it.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - window: The editor of a compose window.
    private func closeWindow(_ model: AppModel, _ window: ComposeModel) async {
        await model.compose.closeWindow(window)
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
        XCTAssertNotEqual(model.undo.offer?.label, "Moved to Drafts", "it says why")
        XCTAssertNil(model.notice)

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
        XCTAssertEqual(model.undo.offer?.label, "Undo failed: the draft is open twice with different edits")
        XCTAssertNil(model.notice)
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

    // MARK: Late reads and closing conversations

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
        XCTAssertNotEqual(model.undo.offer?.label, "Moved to Drafts", "it says why")
        XCTAssertNil(model.notice)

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

    // MARK: A Trash that fails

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
        XCTAssertEqual(model.errorToast, .draftNotDiscarded)
        if case .draftDiscarded = model.undo.offer?.kind {
            XCTFail("a discard that did not happen is offered for undo")
        }

        // Retry, once deleting works, is the Trash again.
        service.failDelete(with: nil)
        await model.retryErrorToast()
        XCTAssertNil(model.errorToast)
        XCTAssertTrue(quick.compose.isDiscarded)
        XCTAssertFalse(quick.isOpen, "the box closed")
        XCTAssertNil(service.savedDraft(draftID), "the row is gone")
        XCTAssertEqual(service.savedDraftCount, 0)
        guard case .draftDiscarded = model.undo.offer?.kind else {
            return XCTFail("no undo of the discard")
        }
    }

    /// Text typed after the failed Trash is not thrown away by Retry: it
    /// is saved, and the box stays.
    func testRetryAfterAFailedTrashKeepsWhatWasTypedSince() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Revised")
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await model.discardQuickReply()
        XCTAssertTrue(quick.compose.owesDiscard)
        service.failDelete(with: nil)
        quick.setUserText("Revised again")
        XCTAssertFalse(quick.compose.owesDiscard)

        await model.retryErrorToast()
        XCTAssertFalse(quick.compose.isDiscarded)
        XCTAssertTrue(quick.isOpen)
        XCTAssertTrue(try XCTUnwrap(service.savedDraft(draftID)).markdown.contains("Revised again"))
        XCTAssertNil(quick.compose.saveError)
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
                XCTAssertFalse(quick.compose.isErasedAnswer, "nothing was erased here")
            }
            await model.perform(.undo)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "restored \(restored)")
            XCTAssertNil(service.savedDraft(draftID), "restored \(restored)")
            XCTAssertNil(model.notice)
        }
    }

    // MARK: Unchanged and erased replies

    /// The reader is left with the unchanged, restored reply that was
    /// queued with nothing typed: its draft stays, and Undo queues it.
    func testLeavingTheReaderKeepsAnUnchangedCancelledReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model, text: nil)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        try await { @MainActor in
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            XCTAssertEqual(quick.compose.savedDraftID, draftID)
            quick.close()
            model.reader.dropQuickReply()
            await quick.compose.closeFinished()
        }()
        XCTAssertNotNil(service.savedDraft(draftID), "the draft survives navigation")

        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 1)
        XCTAssertNil(service.savedDraft(draftID))
        XCTAssertNil(model.notice)
    }

    /// The user erases the restored reply. Whether Undo comes at once or
    /// after an autosave wrote the erasure, nothing is queued and the
    /// draft is deleted.
    func testAnErasedReplyIsNotQueuedBeforeOrAfterAutosave() async throws {
        for autosaved in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()
            await model.openQuickReply(nil)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("")
            XCTAssertTrue(quick.compose.isEmptiedAnswer)
            if autosaved {
                await quick.compose.saveNow()
                XCTAssertFalse(quick.compose.hasUnsavedEdit, "the erasure is saved")
                XCTAssertNotNil(service.savedDraft(draftID))
            }
            XCTAssertTrue(quick.compose.isErasedAnswer, "autosaved \(autosaved)")

            await model.perform(.undo)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "autosaved \(autosaved)")
            XCTAssertNil(service.savedDraft(draftID), "autosaved \(autosaved)")
        }
    }

    /// Typing again after a saved erasure makes it a reply again.
    func testTextTypedAfterASavedErasureIsQueued() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("")
        await quick.compose.saveNow()
        quick.setUserText("Second thoughts")
        await quick.compose.saveNow()
        XCTAssertFalse(quick.compose.isErasedAnswer)

        await model.perform(.undo)
        XCTAssertTrue(try onlyQueuedText(service).contains("Second thoughts"))
        XCTAssertNil(service.savedDraft(draftID))
    }

    /// Send is pressed while the editor's save is still running, and the
    /// draft is opened the other way meanwhile: nothing opens. When the
    /// send works there is one message and no editor of the draft; when
    /// it fails the sending editor is edited again, with the latest
    /// text, and opening the draft shows that editor.
    func testADraftBeingSentIsNotOpened() async throws {
        for first in Opening.allCases {
            for fails in [false, true] {
                let name: String = "\(first), send fails \(fails)"
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                let draftID: Int64 = try await cancelledReply(service, model)
                await model.refreshDrafts()
                let second: Opening = first == .fromDrafts ? .inQuickReply : .fromDrafts
                await open(first, draftID, in: model)
                let editor: ComposeModel = try XCTUnwrap(model.editor(ofDraft: draftID), name)
                switch first {
                case .fromDrafts:
                    editor.setMarkdown("Updated text")
                case .inQuickReply:
                    try XCTUnwrap(model.reader.quickReply).setUserText("Updated text")
                }
                if fails {
                    service.failSend(with: RimuError.Storage(message: "disk full"))
                }

                service.saveDelay = 0.4
                let saving: Task<Void, Never> = Task { @MainActor in await editor.saveNow() }
                try await Task.sleep(for: .milliseconds(30))
                let sending: Task<Void, Never> = Task { @MainActor in
                    switch first {
                    case .fromDrafts:
                        _ = await editor.send()
                    case .inQuickReply:
                        await model.sendQuickReply()
                    }
                }
                try await Task.sleep(for: .milliseconds(90))
                service.saveDelay = 0
                XCTAssertEqual(editor.phase, .sending, name)
                XCTAssertTrue(model.compose.isQueueing(draftID), name)
                await open(second, draftID, in: model)
                XCTAssertEqual(model.compose.editors(ofDraft: draftID).count, 1, "\(name): no second editor")
                await saving.value
                await sending.value
                XCTAssertFalse(model.compose.isQueueing(draftID), name)

                if fails {
                    XCTAssertEqual(try service.outbox(accountId: 1).count, 0, name)
                    XCTAssertEqual(editor.phase, .editing, name)
                    XCTAssertTrue(editor.draft.markdown.contains("Updated text"), name)
                    service.failSend(with: nil)
                    await open(second, draftID, in: model)
                    XCTAssertTrue(model.editor(ofDraft: draftID) === editor, name)
                    XCTAssertEqual(model.compose.editors(ofDraft: draftID).count, 1, name)
                } else {
                    XCTAssertEqual(try service.outbox(accountId: 1).count, 1, name)
                    XCTAssertTrue(try XCTUnwrap(service.sentDrafts.last).markdown.contains("Updated text"), name)
                    await open(second, draftID, in: model)
                    XCTAssertFalse(isOpen(draftID, in: model), name)
                    XCTAssertFalse(
                        model.compose.models.values.contains { $0.phase == .editing && $0.draft.markdown.contains("Original reply") },
                        name)
                    XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "\(name): one copy")
                }
            }
        }
    }

    // MARK: One operation owns a draft

    /// Undo of Cancel owns the draft while it waits for the box to save.
    /// Send pressed in the box meanwhile does nothing, the draft stays
    /// owned, nothing opens it, and Undo queues the latest text once.
    func testSendPressedWhileUndoOwnsTheDraftDoesNothing() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Updated text")

        service.saveDelay = 0.4
        let undoing: Task<Void, Never> = Task { @MainActor in await model.perform(.undo) }
        try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }
        service.saveDelay = 0
        await model.sendQuickReply()
        XCTAssertTrue(model.compose.isQueueing(draftID), "Undo still owns the draft")
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "the box sent nothing")
        await model.openSavedDraft(draftID)
        XCTAssertFalse(model.compose.models.values.contains { $0.savedDraftID == draftID })
        await undoing.value

        XCTAssertFalse(model.compose.isQueueing(draftID))
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated text"), text)
        await model.openSavedDraft(draftID)
        XCTAssertFalse(isOpen(draftID, in: model))
        let again: Int64? = await quick.compose.send()
        XCTAssertNil(again)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "one copy")
    }

    /// A new reply whose first save is still running when Send is
    /// pressed: the draft is owned by the send from the moment the save
    /// gives it an id, so opening it from Drafts while the send goes on
    /// opens nothing, and only the latest text is queued.
    func testADraftThatGetsItsIdDuringSendIsOwnedByTheSend() async throws {
        for fails in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(.reply, to: 3)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("First version")
            XCTAssertNil(quick.compose.savedDraftID)
            if fails {
                service.failSend(with: RimuError.Storage(message: "disk full"))
            }

            service.saveDelay = 0.3
            service.sendDelay = 0.4
            let saving: Task<Void, Never> = Task { @MainActor in await quick.compose.saveNow() }
            try await Task.sleep(for: .milliseconds(40))
            quick.setUserText("Final version")
            let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
            try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
            service.saveDelay = 0
            let draftID: Int64 = try XCTUnwrap(try service.drafts().first?.id)
            try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID == draftID }
            XCTAssertTrue(model.compose.isQueueing(draftID), "fails \(fails): owned as soon as it has an id")
            await model.refreshDrafts()
            await model.openSavedDraft(draftID)
            XCTAssertFalse(model.compose.models.values.contains { $0.savedDraftID == draftID && $0 !== quick.compose })
            XCTAssertTrue(model.compose.pendingOpen.isEmpty, "fails \(fails)")
            await saving.value
            await sending.value
            service.sendDelay = 0
            XCTAssertFalse(model.compose.isQueueing(draftID), "fails \(fails): given back")

            if fails {
                XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
                XCTAssertEqual(quick.compose.phase, .editing)
                XCTAssertTrue(quick.compose.draft.markdown.contains("Final version"))
                await model.openSavedDraft(draftID)
                XCTAssertTrue(model.editor(ofDraft: draftID) === quick.compose, "the one editor, with the latest text")
            } else {
                let text: String = try onlyQueuedText(service)
                XCTAssertTrue(text.contains("Final version"), text)
                XCTAssertFalse(text.contains("First version"), text)
                await model.openSavedDraft(draftID)
                XCTAssertFalse(isOpen(draftID, in: model))
                XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "one copy")
            }
        }
    }

    /// Undo of Cancel is pressed while a send from the editor owns the
    /// draft, and the send then fails: the offer is still there, and
    /// Undo then queues the message.
    func testUndoPressedDuringASendThatFailsStaysAvailable() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.setMarkdown("Updated text")
        service.failSend(with: RimuError.Storage(message: "disk full"))
        service.sendDelay = 0.4
        let sending: Task<Int64?, Never> = Task { @MainActor in await window.send() }
        try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }

        await model.undoFromBar()
        XCTAssertEqual(offeredDraft(model), draftID, "the offer is still there")
        let sent: Int64? = await sending.value
        XCTAssertNil(sent)
        service.sendDelay = 0
        service.failSend(with: nil)
        XCTAssertEqual(window.phase, .editing)
        XCTAssertEqual(offeredDraft(model), draftID)

        await model.undoFromBar()
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("Updated text"), text)
    }

    /// A quick reply whose Trash failed, as the tests below start.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    /// - Returns: The box, with "Revised" typed, and its draft.
    private func failedTrash(_ service: FakeMailService, _ model: AppModel) async throws -> (QuickReplyModel, Int64) {
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Revised")
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await model.discardQuickReply()
        service.failDelete(with: nil)
        XCTAssertEqual(model.errorToast, .draftNotDiscarded)
        XCTAssertTrue(quick.compose.owesDiscard)
        return (quick, draftID)
    }

    /// Send is pressed after a failed Trash, and Retry while the send
    /// goes on: the message is sent, and nothing is discarded or
    /// offered as discarded.
    func testRetryOfAFailedTrashDoesNothingOnceTheDraftIsBeingSent() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        service.sendDelay = 0.3
        let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
        try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }
        XCTAssertNil(model.errorToast, "the send retired the Retry")
        await model.retryErrorToast()
        XCTAssertFalse(quick.compose.isDiscarded)
        await quick.compose.discard()
        XCTAssertFalse(quick.compose.isDiscarded, "Trash does nothing while it is sent")
        await sending.value
        service.sendDelay = 0

        XCTAssertFalse(quick.compose.isDiscarded)
        XCTAssertTrue(try onlyQueuedText(service).contains("Revised"))
        if case .draftDiscarded = model.undo.offer?.kind {
            XCTFail("a sent message is offered as discarded")
        }
    }

    /// The other order: Retry discards, and Send pressed while it does,
    /// or after, queues nothing.
    func testSendDoesNothingOnceTheDraftIsBeingDiscarded() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        let retrying: Task<Void, Never> = Task { @MainActor in await model.retryErrorToast() }
        try await QuickReplyFixtures.waitUntil { quick.compose.isDiscarding || quick.compose.isDiscarded }
        let during: Int64? = await quick.compose.send()
        XCTAssertNil(during)
        await retrying.value
        let after: Int64? = await quick.compose.send()
        XCTAssertNil(after)

        XCTAssertTrue(quick.compose.isDiscarded)
        XCTAssertNil(service.savedDraft(draftID))
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "a discarded draft is not queued")
        guard case .draftDiscarded = model.undo.offer?.kind else {
            return XCTFail("no undo of the discard")
        }
    }

    /// The box is moved into a compose window (⌘O) before Retry: Retry
    /// still discards the unchanged draft, from the window.
    func testRetryOfAFailedTrashFollowsTheEditorIntoItsWindow() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        model.openQuickReplyInFullEditor()
        XCTAssertNil(model.reader.quickReply)
        XCTAssertTrue(model.compose.model(for: quick.compose.id) === quick.compose)
        XCTAssertTrue(quick.compose.owesDiscard)

        await model.retryErrorToast()
        XCTAssertTrue(quick.compose.isDiscarded, "the window closes on this")
        XCTAssertNil(service.savedDraft(draftID))
        XCTAssertEqual(service.savedDraftCount, 0)
        guard case .draftDiscarded = model.undo.offer?.kind else {
            return XCTFail("no undo of the discard")
        }
    }

    /// A second app over the same store (a restart) restores the reply
    /// that was queued with nothing typed and cancelled. It knows from
    /// the store that the draft is a message out of the Outbox: leaving
    /// the conversation keeps it. A draft of that kind that was changed
    /// and emptied by hand since is an ordinary empty draft and goes.
    func testAFreshAppKeepsAnUnchangedCancelledReply() async throws {
        for ordinary in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let first: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, first, text: nil)
            if ordinary {
                // Saved again with other content: no longer the message that came out.
                var changed: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))
                changed.subject = "Re: Subject 3 "
                _ = try service.saveDraft(draftId: draftID, draft: changed)
                changed.subject = "Re: Subject 3"
                _ = try service.saveDraft(draftId: draftID, draft: changed)
                service.forgetCancelled(draftID)
            }

            let fresh: AppModel = await QuickReplyFixtures.makeModel(service)
            await fresh.refreshDrafts()
            await fresh.loadSavedQuickReply(in: fresh.reader)
            try await { @MainActor in
                let restored: QuickReplyModel = try XCTUnwrap(fresh.reader.quickReply)
                XCTAssertEqual(restored.compose.savedDraftID, draftID)
                XCTAssertTrue(restored.compose.isEmptiedAnswer)
                XCTAssertFalse(restored.compose.hasUnsavedEdit)
                XCTAssertEqual(restored.compose.isCancelledMessage, !ordinary)
                XCTAssertEqual(restored.compose.isErasedAnswer, ordinary)
                fresh.reader.dropQuickReply()
                await restored.compose.closeFinished()
            }()
            XCTAssertEqual(service.savedDraft(draftID) != nil, !ordinary, "ordinary \(ordinary)")
        }
    }

    // MARK: Retry of a failed Trash, and when Undo goes

    /// Whether the undo bar or its history still offers Undo of Cancel
    /// for a saved draft.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft.
    ///   - model: The app.
    /// - Returns: `true` while such an offer exists.
    private func offersCancelUndo(_ draftID: Int64, in model: AppModel) -> Bool {
        let offers: [UndoOffer] = model.undo.history.entries.map(\.offer) + [model.undo.offer].compactMap { $0 }
        return offers.contains { offer in
            if case .outgoingCancelled(let offered, _) = offer.kind {
                return offered == draftID
            }
            return false
        }
    }

    /// Whether the app offers to bring a discarded draft back.
    ///
    /// - Parameter model: The app.
    /// - Returns: `true` when the bar or its history holds "Draft discarded".
    private func offersDiscardUndo(_ model: AppModel) -> Bool {
        let offers: [UndoOffer] = model.undo.history.entries.map(\.offer) + [model.undo.offer].compactMap { $0 }
        return offers.contains { offer in
            if case .draftDiscarded = offer.kind {
                return true
            }
            return false
        }
    }

    /// Trash fails in a quick reply, the conversation is left, and the
    /// draft is opened from Drafts and saved with new text in another
    /// editor. The old Retry is gone, and what it would have run does
    /// nothing: the newer draft stays and no stale copy is offered back.
    func testAnOldTrashRetryDoesNotDeleteANewerSavedVersion() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        let oldRetry: (@MainActor () async -> Void)? = model.errorRetry
        XCTAssertNotNil(oldRetry)

        model.reader.dropQuickReply()
        await quick.compose.closeFinished()
        XCTAssertNil(model.errorToast, "the editor left the screen: its Retry went with it")
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        XCTAssertFalse(window === quick.compose)
        window.setMarkdown("Latest saved version")
        await window.saveNow()
        await closeWindow(model, window)
        XCTAssertEqual(service.savedDraft(draftID)?.markdown, "Latest saved version")

        await model.retryErrorToast()
        await oldRetry?()
        XCTAssertEqual(service.savedDraft(draftID)?.markdown, "Latest saved version", "the newer draft stays")
        XCTAssertEqual(service.savedDraftCount, 1)
        XCTAssertFalse(offersDiscardUndo(model))
        XCTAssertFalse(quick.compose.isDiscarded)
    }

    /// The same without leaving first: the draft is written by a second
    /// editor while the first is still on screen. The toast goes when
    /// the saved version changes, and the old Retry does nothing.
    func testATrashRetryGoesWhenTheSavedVersionChanges() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        let oldRetry: (@MainActor () async -> Void)? = model.errorRetry
        var newer: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))
        newer.markdown = "Latest saved version"
        _ = try service.saveDraft(draftId: draftID, draft: newer)
        model.compose.noteChanged(draftID)

        await oldRetry?()
        XCTAssertEqual(service.savedDraft(draftID)?.markdown, "Latest saved version")
        XCTAssertFalse(quick.compose.isDiscarded)
        XCTAssertFalse(offersDiscardUndo(model))
    }

    /// A send of another draft that fails leaves the Retry of this
    /// draft's failed Trash alone.
    func testAnotherDraftsSendLeavesTheTrashRetry() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        var other: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))
        other.inReplyTo = nil
        other.subject = "Another message"
        other.markdown = "Other text"
        let otherID: Int64 = try service.saveDraft(draftId: nil, draft: other)
        await model.openSavedDraft(otherID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == otherID })
        service.failSend(with: RimuError.Storage(message: "disk full"))
        let sent: Int64? = await window.send()
        XCTAssertNil(sent)
        service.failSend(with: nil)

        XCTAssertEqual(model.errorToast, .draftNotDiscarded, "the first draft's Retry is still there")
        XCTAssertTrue(quick.compose.owesDiscard)
        await model.retryErrorToast()
        XCTAssertTrue(quick.compose.isDiscarded)
        XCTAssertNil(service.savedDraft(draftID))
        XCTAssertNotNil(service.savedDraft(otherID))
    }

    /// The first save of a new reply has stored the draft but not yet
    /// returned its id when Send is pressed with newer text, and the
    /// list of drafts is refreshed meanwhile. Opening the draft, from
    /// Drafts or by the conversation's automatic restore, waits for the
    /// id to reach the editor and then opens nothing: only the latest
    /// text is queued, once.
    func testADraftWhoseFirstSaveIsStillReturningIsNotOpened() async throws {
        for opening in Opening.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(.reply, to: 3)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("First version")

            service.saveReturnDelay = 0.5
            service.sendDelay = 0.3
            let saving: Task<Void, Never> = Task { @MainActor in await quick.compose.saveNow() }
            try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
            quick.setUserText("Final version")
            let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
            try await QuickReplyFixtures.waitUntil { quick.compose.phase == .sending }
            await model.refreshDrafts()
            let draftID: Int64 = try XCTUnwrap(model.drafts.first?.id)
            XCTAssertNil(quick.compose.savedDraftID, "\(opening): stored, and the editor has no id yet")
            XCTAssertFalse(model.compose.isQueueing(draftID))

            switch opening {
            case .fromDrafts:
                await model.openSavedDraft(draftID)
            case .inQuickReply:
                // The conversation is shown again without the sending box.
                model.reader.quickReply = nil
                await model.loadSavedQuickReply(in: model.reader)
                XCTAssertNil(model.reader.quickReply, "\(opening)")
            }
            XCTAssertEqual(quick.compose.savedDraftID, draftID, "\(opening): the opening waited for the id")
            XCTAssertFalse(model.compose.models.values.contains { $0.savedDraftID == draftID && $0 !== quick.compose })
            service.saveReturnDelay = 0
            await saving.value
            await sending.value
            service.sendDelay = 0

            let text: String = try onlyQueuedText(service)
            XCTAssertTrue(text.contains("Final version"), "\(opening): \(text)")
            XCTAssertFalse(text.contains("First version"), "\(opening): \(text)")
            await model.openSavedDraft(draftID)
            XCTAssertFalse(isOpen(draftID, in: model), "\(opening)")
            XCTAssertEqual(try service.outbox(accountId: 1).count, 1, "\(opening): one copy")
        }
    }

    /// The store cannot say whether a restored draft is a message out
    /// of the Outbox: the draft is not restored into a box at all, so
    /// leaving the conversation deletes nothing, and once the store
    /// answers the reply comes back as the cancelled message it is.
    func testAFailedCancelledLookupKeepsTheDraft() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let first: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, first, text: nil)
        let before: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))

        let fresh: AppModel = await QuickReplyFixtures.makeModel(service)
        await fresh.refreshDrafts()
        service.cancelledLookupError = RimuError.Storage(message: "disk I/O error")
        await fresh.loadSavedQuickReply(in: fresh.reader)
        XCTAssertNil(fresh.reader.quickReply, "not restored while the answer is unknown")
        fresh.reader.dropQuickReply()
        XCTAssertEqual(service.savedDraft(draftID), before)

        service.cancelledLookupError = nil
        XCTAssertTrue(try service.draftIsCancelledMessage(draftId: draftID), "still the cancelled message")
        await fresh.loadSavedQuickReply(in: fresh.reader)
        let restored: QuickReplyModel = try XCTUnwrap(fresh.reader.quickReply)
        XCTAssertTrue(restored.compose.isCancelledMessage)
        XCTAssertFalse(restored.compose.isErasedAnswer)
        fresh.reader.dropQuickReply()
        await restored.compose.closeFinished()
        XCTAssertEqual(service.savedDraft(draftID), before)
    }

    /// Undo of Cancel is pressed while a send owns the draft and the
    /// send then works: the draft is gone, and so is "Moved to Drafts",
    /// from the bar and from the history. The same after a plain send
    /// and after a Trash of the cancelled draft.
    func testUndoOfCancelGoesOnceTheDraftIsSentOrDiscarded() async throws {
        for ending in ["send during undo", "send", "trash"] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            XCTAssertTrue(offersCancelUndo(draftID, in: model), ending)
            await model.openSavedDraft(draftID)
            let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
            window.setMarkdown("Updated text")
            if ending == "trash" {
                await window.discard()
                XCTAssertTrue(window.isDiscarded)
            } else {
                service.sendDelay = ending == "send" ? 0 : 0.3
                let sending: Task<Int64?, Never> = Task { @MainActor in await window.send() }
                if ending != "send" {
                    try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }
                    await model.undoFromBar()
                    XCTAssertEqual(offeredDraft(model), draftID, "kept while the send may still fail")
                }
                let sent: Int64? = await sending.value
                XCTAssertNotNil(sent, ending)
                service.sendDelay = 0
            }
            XCTAssertFalse(offersCancelUndo(draftID, in: model), ending)
        }
    }

    // MARK: Late quick replies and drafts that cannot be read

    /// A second conversation (thread 200, message 4) beside the fixture's.
    ///
    /// - Parameter service: The fake.
    private func addSecondConversation(_ service: FakeMailService) {
        service.addMessages([4], to: 10, read: true)
        service.setThread([4], threadId: 200)
    }

    /// Reply is pressed under one conversation and its result comes
    /// late, after the reader moved to another conversation: restoring
    /// the saved reply and starting a fresh one both install nothing
    /// under the other conversation, and nothing can be sent there to
    /// the first conversation's recipient.
    func testALateQuickReplyIsNotPutUnderAnotherConversation() async throws {
        for saved in [true, false] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            addSecondConversation(service)
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            if saved {
                _ = try await cancelledReply(service, model)
                await model.refreshDrafts()
                service.loadDelay = 0.3
            } else {
                service.replyDraftDelay = 0.3
            }
            model.reader.dropQuickReply()
            let opening: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(nil) }
            try await Task.sleep(for: .milliseconds(60))
            await model.open(4)
            XCTAssertEqual(model.reader.state.row?.threadId, 200)
            await opening.value
            service.loadDelay = 0
            service.replyDraftDelay = 0

            XCTAssertEqual(model.reader.state.row?.threadId, 200, "saved \(saved)")
            XCTAssertNil(model.reader.quickReply, "saved \(saved): nothing of thread 100 under thread 200")
            await model.sendQuickReply()
            XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "saved \(saved)")
        }
    }

    /// A late result does not replace a reply begun meanwhile, and a
    /// box of another conversation that is in the reader all the same
    /// is not sent.
    func testALateQuickReplyDoesNotReplaceANewerOneAndAStrayBoxIsNotSent() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        addSecondConversation(service)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        service.replyDraftDelay = 0.3
        let first: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, to: 3) }
        try await Task.sleep(for: .milliseconds(60))
        service.replyDraftDelay = 0
        await model.openQuickReply(.reply, to: 2)
        let newer: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        newer.setUserText("Newer reply")
        await first.value
        XCTAssertTrue(model.reader.quickReply === newer, "the late result did not replace it")

        await model.open(4)
        model.reader.quickReply = newer
        await model.sendQuickReply()
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "a box of thread 100 is not sent under thread 200")
        XCTAssertEqual(newer.compose.phase, .editing)
    }

    /// The saved reply of the conversation cannot be read when Reply is
    /// pressed: no second reply is started and the failure is said.
    /// Once it can be read, the same draft opens, and Undo of Cancel
    /// queues what was saved last, once.
    func testReplyOnADraftThatCannotBeReadStartsNoSecondDraft() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        service.cancelledLookupError = RimuError.Storage(message: "disk I/O error")
        await model.openQuickReply(nil)
        XCTAssertNotEqual(model.reader.quickReply?.isEditing, true, "no box to type a second reply in")
        XCTAssertEqual(model.notice?.hasPrefix("Could not open the draft"), true, model.notice ?? "no notice")
        XCTAssertEqual(service.savedDraftCount, 1)
        XCTAssertTrue(service.savedDraft(draftID)?.markdown.contains("Original reply") == true)

        service.cancelledLookupError = nil
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(quick.compose.savedDraftID, draftID, "the original draft")
        quick.setUserText("My new reply")
        await quick.compose.saveNow()
        XCTAssertEqual(service.savedDraftCount, 1)
        await model.perform(.undo)
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("My new reply"), text)
        XCTAssertEqual(service.savedDraftCount, 0)
    }

    /// A draft that is listed but gone by the time Reply is pressed is
    /// no reason to refuse: a new reply starts.
    func testReplyOnADraftThatIsGoneStartsANewReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        _ = try service.deleteDraft(draftId: draftID)
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.isEditing)
        XCTAssertNil(quick.compose.savedDraftID)
    }

    /// Trash fails in a quick reply and the reply is moved into a
    /// window, which then closes: the Retry goes with the window, and
    /// what it would have run deletes nothing, also when the editor is
    /// kept without a window because its closing save failed.
    func testRetryOfAFailedTrashGoesWhenItsWindowCloses() async throws {
        for closeFails in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let (quick, draftID) = try await failedTrash(service, model)
            let owed: String = quick.compose.draft.markdown
            model.openQuickReplyInFullEditor()
            let oldRetry: (@MainActor () async -> Void)? = model.errorRetry
            XCTAssertNotNil(oldRetry)
            if closeFails {
                quick.compose.setMarkdown("Edited in the window")
                service.failSave(with: RimuError.Storage(message: "disk full"))
            }
            await closeWindow(model, quick.compose)
            service.failSave(with: nil)
            XCTAssertNil(model.errorToast, "close fails \(closeFails): the Retry went with the window")
            XCTAssertEqual(model.compose.isKept(quick.compose.id), closeFails)
            if closeFails {
                // Back to exactly what Trash was pressed on.
                quick.compose.setMarkdown(owed)
                XCTAssertFalse(quick.compose.owesDiscard, "closing the window gave the Trash up")
            }

            await model.retryErrorToast()
            await oldRetry?()
            XCTAssertNotNil(service.savedDraft(draftID), "close fails \(closeFails): the draft stays")
            XCTAssertFalse(quick.compose.isDiscarded, "close fails \(closeFails)")
            XCTAssertFalse(offersDiscardUndo(model), "close fails \(closeFails)")
        }
    }

    /// A cancelled reply is erased and the conversation left: its draft
    /// is deleted, and "Moved to Drafts" goes with it. While the
    /// deletion fails the draft is there and the offer stays.
    func testUndoOfCancelGoesWhenAnErasedReplyIsDeleted() async throws {
        for deletionFails in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()
            await model.openQuickReply(nil)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("")
            if deletionFails {
                service.failDelete(with: RimuError.Storage(message: "disk full"))
            }
            model.reader.dropQuickReply()
            await quick.compose.closeFinished()
            service.failDelete(with: nil)

            XCTAssertEqual(service.savedDraft(draftID) != nil, deletionFails)
            XCTAssertEqual(offersCancelUndo(draftID, in: model), deletionFails, "deletion fails \(deletionFails)")
        }
    }

    /// Trash fails on an unchanged cancelled reply and Undo of Cancel
    /// then queues it: the message is queued once and the Retry of the
    /// failed Trash is gone.
    func testTheTrashRetryGoesWhenUndoQueuesTheDraft() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await model.discardQuickReply()
        service.failDelete(with: nil)
        XCTAssertEqual(model.errorToast, .draftNotDiscarded)

        await model.perform(.undo)
        XCTAssertTrue(try onlyQueuedText(service).contains("Original reply"))
        XCTAssertNil(service.savedDraft(draftID))
        XCTAssertNil(model.errorToast, "nothing left to discard")
        XCTAssertNil(model.errorRetry)
    }

    // MARK: The latest request and the box pressed in

    /// Reply on one message is asked for and read slowly; Reply on
    /// another message is asked for meanwhile and applied. The older
    /// answer, when it comes, changes nothing: the text typed for the
    /// second message goes to that message's sender.
    func testOnlyTheLatestReplyRequestIsApplied() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.replyAll, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)

        service.replyDraftDelay = 0.4
        let older: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, to: 3) }
        try await Task.sleep(for: .milliseconds(80))
        service.replyDraftDelay = 0
        await model.openQuickReply(.reply, to: 2)
        XCTAssertEqual(quick.targetID, 2)
        XCTAssertEqual(quick.compose.draft.info().to, ["sender2@example.com"])
        quick.setUserText("For the second sender only")
        await older.value

        XCTAssertTrue(model.reader.quickReply === quick)
        XCTAssertEqual(quick.targetID, 2, "the older request was not applied")
        XCTAssertEqual(quick.compose.draft.info().to, ["sender2@example.com"])
        await model.sendQuickReply()
        let queued: OutboxEntry = try XCTUnwrap(try service.outbox(accountId: 1).first)
        XCTAssertEqual(queued.recipients, ["sender2@example.com"])
        XCTAssertTrue(try onlyQueuedText(service).contains("For the second sender only"))
        XCTAssertEqual(service.sentDrafts.last?.inReplyTo, 2)
    }

    /// Send is pressed in the mailbox tab's box and another tab, with a
    /// closed box of its own, comes forward before the send runs: the
    /// box Send was pressed in is sent, and the other tab's draft stays.
    func testSendActsOnTheBoxItWasPressedIn() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        addSecondConversation(service)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openInNewTab(4)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        await model.openQuickReply(.reply)
        let other: QuickReplyModel = try XCTUnwrap(tab.reader.quickReply)
        other.setUserText("Unfinished notes")
        await other.compose.saveNow()
        model.closeQuickReply()
        XCTAssertFalse(other.isOpen)
        model.tabs.selectMailbox()
        await model.openQuickReply(.reply, to: 3)
        let mine: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        mine.setUserText("For the first conversation")

        XCTAssertTrue(model.handleQuickReplyKey(.compose(.send)))
        model.tabs.activate(tab)
        XCTAssertTrue(model.activeReader === tab.reader)
        try await QuickReplyFixtures.waitUntil { (try? service.outbox(accountId: 1).count) == 1 }

        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains("For the first conversation"), text)
        XCTAssertEqual(other.compose.phase, .editing)
        XCTAssertEqual(service.savedDraftCount, 1, "the other tab's draft stays saved")
        // Send on the other tab's closed box does nothing either.
        await model.sendQuickReply()
        XCTAssertEqual(try service.outbox(accountId: 1).count, 1)
    }

    /// "Couldn't start forwarding" is retried after the reader moved to
    /// another conversation: nothing is made or changed there, with or
    /// without a box open. Under its own conversation Retry forwards.
    func testForwardRetryStaysWithItsConversation() async throws {
        for place in ["same", "other", "other with a box"] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            addSecondConversation(service)
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            service.failForward(with: RimuError.Storage(message: "disk full"))
            await model.openQuickReply(.forward, to: 3)
            service.failForward(with: nil)
            XCTAssertEqual(model.errorToast, .forwardNotStarted, place)
            XCTAssertNil(model.reader.quickReply)
            var box: QuickReplyModel?
            if place != "same" {
                await model.open(4)
            }
            if place == "other with a box" {
                // The toast is still there for the test: take what it runs.
                let retry: (@MainActor () async -> Void)? = model.errorRetry
                await model.openQuickReply(.reply)
                box = try XCTUnwrap(model.reader.quickReply)
                await retry?()
            } else {
                await model.retryErrorToast()
            }

            switch place {
            case "same":
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                XCTAssertEqual(quick.mode, .forward)
                XCTAssertEqual(quick.targetID, 3)
            case "other":
                XCTAssertNil(model.reader.quickReply, "nothing of thread 100 under thread 200")
            default:
                XCTAssertTrue(model.reader.quickReply === box)
                XCTAssertEqual(box?.mode, .reply)
                XCTAssertEqual(box?.targetID, 4)
                XCTAssertEqual(box?.compose.draft.info().to, ["sender4@example.com"])
            }
        }
    }

    /// Trash fails on a saved reply and Esc closes the box: the Retry
    /// goes, and what it would have run deletes nothing.
    func testEscRetiresTheTrashRetry() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Revised")
        await quick.compose.saveNow()
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        await model.discardQuickReply()
        service.failDelete(with: nil)
        XCTAssertEqual(model.errorToast, .draftNotDiscarded)
        let oldRetry: (@MainActor () async -> Void)? = model.errorRetry

        model.closeQuickReply()
        XCTAssertNil(model.errorToast, "the Retry went with the open box")
        await model.retryErrorToast()
        await oldRetry?()
        XCTAssertTrue(service.savedDraft(draftID)?.markdown.contains("Revised") == true, "the draft stays")
        XCTAssertFalse(quick.compose.isDiscarded)
        XCTAssertFalse(offersDiscardUndo(model))
    }

    /// The reply that cannot be read is still listed, behind a newer
    /// saved reply of the same conversation: Reply says so and starts
    /// nothing. When the unreadable one is gone instead, the other
    /// saved reply opens. No third draft either way.
    func testAFailedReadIsFoundBehindANewerDraft() async throws {
        for gone in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model)
            await model.refreshDrafts()
            var second: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))
            second.markdown = "Second reply"
            if gone {
                _ = try service.deleteDraft(draftId: draftID)
            } else {
                // Only the first draft cannot be read: the second could be opened.
                service.cancelledLookupFailsOnly = draftID
                service.cancelledLookupError = RimuError.Storage(message: "disk I/O error")
            }
            // The app's list still has only the first draft. The second
            // is saved while the first is read, or, when the first is
            // gone and its read fails at once, just before.
            var secondID: Int64 = 0
            if gone {
                secondID = try service.saveDraft(draftId: nil, draft: second)
            }
            service.loadDelay = 0.3
            let opening: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(nil) }
            try await Task.sleep(for: .milliseconds(60))
            if !gone {
                secondID = try service.saveDraft(draftId: nil, draft: second)
            }
            await opening.value
            service.loadDelay = 0

            XCTAssertEqual(service.savedDraftCount, gone ? 1 : 2, "gone \(gone)")
            if gone {
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                XCTAssertEqual(quick.compose.savedDraftID, secondID, "the saved reply that is left")
            } else {
                XCTAssertNotEqual(model.reader.quickReply?.isEditing, true, "no blank editor")
                XCTAssertEqual(model.notice?.hasPrefix("Could not open the draft"), true, model.notice ?? "no notice")
            }
        }
    }

    /// Cancel lists the draft and reads the list again before it offers
    /// Undo. A draft deleted in between gets no "Moved to Drafts".
    func testCancelOffersNoUndoForADraftDeletedMeanwhile() async throws {
        for deleted in [true, false] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(.reply, to: 3)
            try XCTUnwrap(model.reader.quickReply).setUserText("Original reply")
            await model.sendQuickReply()
            let outboxID: Int64 = try XCTUnwrap(try service.outbox(accountId: 1).first?.id)
            await model.outbox.refresh()
            model.undo.dismiss()

            service.draftsDelay = 0.3
            let cancelling: Task<Void, Never> = Task { @MainActor in await model.cancelOutgoing(outboxID) }
            try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
            let draftID: Int64 = try XCTUnwrap(try service.drafts().first?.id)
            if deleted {
                _ = try service.deleteDraft(draftId: draftID)
            }
            await cancelling.value
            service.draftsDelay = 0
            XCTAssertEqual(offersCancelUndo(draftID, in: model), !deleted, "deleted \(deleted)")
        }
    }

    // MARK: Changes of recipients, Esc and older lists

    /// The one message in the fake's Outbox.
    ///
    /// - Parameter service: The fake.
    /// - Returns: Its row.
    private func onlyQueued(_ service: FakeMailService) throws -> OutboxEntry {
        let queued: [OutboxEntry] = try service.outbox(accountId: 1)
        XCTAssertEqual(queued.count, 1)
        return try XCTUnwrap(queued.first)
    }

    /// Reply is clicked on a message of one conversation and another is
    /// opened before the task runs; it runs while that one still loads,
    /// with no messages known. Nothing opens there, with or without the
    /// place the click was in. A reply to the loading row itself opens.
    func testAReplyClickIsNotOpenedInAConversationStillLoading() async throws {
        for click in ["with its place", "without a place", "own row"] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            addSecondConversation(service)
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let place: QuickReplyPlace? = click == "with its place" ? model.quickReplyPlace(in: model.reader) : nil
            service.threadOutgoingDelay = 0.3
            let loading: Task<Void, Never> = Task { @MainActor in await model.open(4) }
            try await QuickReplyFixtures.waitUntil { model.reader.state.row?.threadId == 200 }
            XCTAssertTrue(model.reader.state.messages.isEmpty, "still loading")
            await model.openQuickReply(.reply, to: click == "own row" ? 4 : 3, in: place)
            await loading.value
            service.threadOutgoingDelay = 0

            if click == "own row" {
                XCTAssertEqual(model.reader.quickReply?.compose.draft.info().to, ["sender4@example.com"])
                model.reader.quickReply?.setUserText("For the row shown")
            } else {
                XCTAssertNil(model.reader.quickReply, click)
            }
            await model.sendQuickReply()
            XCTAssertEqual(try service.outbox(accountId: 1).map(\.recipients), click == "own row" ? [["sender4@example.com"]] : [])
        }
    }

    /// Two replies are asked for with no box open yet. Whichever is read
    /// first, the box is the one asked for last.
    func testTheLastOfTwoRepliesAskedForOpens() async throws {
        for firstReadEndsFirst in [true, false] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            service.replyDraftDelay = firstReadEndsFirst ? 0.2 : 0.4
            let first: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, to: 3) }
            try await Task.sleep(for: .milliseconds(80))
            service.replyDraftDelay = firstReadEndsFirst ? 0.3 : 0
            let second: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, to: 2) }
            await first.value
            await second.value
            service.replyDraftDelay = 0

            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            XCTAssertEqual(quick.targetID, 2, "first read ends first: \(firstReadEndsFirst)")
            quick.setUserText("For the second sender only")
            await model.sendQuickReply()
            XCTAssertEqual(try onlyQueued(service).recipients, ["sender2@example.com"])
            XCTAssertEqual(service.sentDrafts.last?.inReplyTo, 2)
        }
    }

    /// The saved reply of the conversation is restored on its own while
    /// Reply is still reading: the box that appeared is opened, and one
    /// that is already being written is left alone.
    func testAPendingReplyOpensTheBoxThatAppearedMeanwhile() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        model.reader.dropQuickReply()
        service.loadDelay = 0.3
        let opening: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(nil) }
        try await Task.sleep(for: .milliseconds(60))
        service.loadDelay = 0
        await model.loadSavedQuickReply(in: model.reader)
        let restored: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertFalse(restored.isOpen)
        await opening.value
        XCTAssertTrue(model.reader.quickReply === restored)
        XCTAssertTrue(restored.isOpen)
        XCTAssertEqual(restored.compose.savedDraftID, draftID)
        XCTAssertTrue(model.compose.pendingOpen.isEmpty, "not moved into a window")
    }

    /// Reply all is chosen in the mode menu and read slowly, then Reply,
    /// which the box still shows, is chosen again: the copies are not added.
    func testChoosingTheModeShownDropsTheChangeBeingRead() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        service.replyDraftDelay = 0.3
        quick.toggleModeMenu()
        let all: Task<Void, Never> = Task { @MainActor in await model.chooseQuickReplyMode(.replyAll, of: quick.press) }
        try await QuickReplyFixtures.waitUntil { quick.pendingRetarget != nil }
        quick.toggleModeMenu()
        await model.chooseQuickReplyMode(.reply, of: quick.press)
        quick.setUserText("For one only")
        await all.value

        XCTAssertEqual(quick.mode, .reply)
        await model.sendQuickReply()
        XCTAssertEqual(try onlyQueued(service).recipients, ["sender3@example.com"])
    }

    /// A mode asked for before Send is not sent around: Send does
    /// nothing until the recipients asked for show, then sends to them.
    func testSendWaitsForANewPressWhileRecipientsChange() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.replyAll, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("For one only")
        service.replyDraftDelay = 0.3
        let change: Task<Void, Never> = Task { @MainActor in await model.setQuickReplyMode(.reply, of: quick.press) }
        try await QuickReplyFixtures.waitUntil { quick.pendingRetarget != nil }
        await model.sendQuickReply()
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "not sent to the recipients shown before")
        XCTAssertTrue(quick.isOpen)
        await change.value
        XCTAssertEqual(quick.mode, .reply)
        await model.sendQuickReply()
        XCTAssertEqual(try onlyQueued(service).recipients, ["sender3@example.com"])

        // A change the core refuses is over too: Send works again.
        await model.openQuickReply(.reply, to: 3)
        let next: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        service.failForward(with: RimuError.Storage(message: "disk full"))
        await model.setQuickReplyMode(.forward, of: next.press)
        XCTAssertNil(next.pendingRetarget)
        XCTAssertEqual(next.mode, .reply)
    }

    /// Reply all is asked for while a send is under way (waiting for a
    /// first save): the recipients shown at Send are the ones used.
    func testRecipientsDoNotChangeOnceSendingStarted() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("For one only")
        service.saveReturnDelay = 0.4
        let saving: Task<Void, Never> = Task { @MainActor in await quick.compose.saveNow() }
        try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
        let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
        try await QuickReplyFixtures.waitUntil { quick.compose.phase == .sending }
        await model.setQuickReplyMode(.replyAll, of: quick.press)
        XCTAssertEqual(quick.mode, .reply)
        await saving.value
        await sending.value
        XCTAssertEqual(try onlyQueued(service).recipients, ["sender3@example.com"])
    }

    /// Undo of Cancel queues what the box shows: a change of mode being
    /// read when Undo is pressed is not applied to what it queues.
    func testAChangeBeingReadIsNotQueuedByUndo() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.refreshDrafts()
        await model.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Updated text")
        service.replyDraftDelay = 0.15
        service.saveDelay = 0.4
        let change: Task<Void, Never> = Task { @MainActor in await model.setQuickReplyMode(.replyAll, of: quick.press) }
        try await QuickReplyFixtures.waitUntil { quick.pendingRetarget != nil }
        let undoing: Task<Void, Never> = Task { @MainActor in await model.perform(.undo) }
        try await QuickReplyFixtures.waitUntil { model.compose.isQueueing(draftID) }
        await change.value
        await undoing.value
        service.saveDelay = 0
        XCTAssertEqual(quick.mode, .reply)
        XCTAssertEqual(try onlyQueued(service).recipients, ["sender3@example.com"])
    }

    /// A switch to another message is being read when Esc closes the
    /// box: the box stays closed and its draft keeps the recipient shown.
    func testEscDropsTheChangeBeingRead() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply, to: 2)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("For the second sender only")
        service.replyDraftDelay = 0.3
        let change: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, to: 3) }
        try await QuickReplyFixtures.waitUntil { quick.pendingRetarget != nil }
        model.closeQuickReply()
        await change.value
        try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID != nil }

        XCTAssertFalse(quick.isOpen, "stays closed")
        XCTAssertEqual(quick.targetID, 2)
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertEqual(service.savedDraft(draftID)?.to, ["sender2@example.com"])
        XCTAssertEqual(service.savedDraft(draftID)?.inReplyTo, 2)
    }

    /// Trash fails, then Esc keeps the draft and its save fails: that
    /// is a failed save, and Retry saves the text to the same draft.
    func testAFailedSaveAfterEscIsRetriedAsASave() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let (quick, draftID) = try await failedTrash(service, model)
        service.failSave(with: RimuError.Storage(message: "disk full"))
        model.closeQuickReply()
        try await QuickReplyFixtures.waitUntil { model.errorToast != nil }
        service.failSave(with: nil)
        XCTAssertEqual(model.errorToast, .draftNotSaved)
        try await QuickReplyFixtures.waitUntil { quick.isOpen }

        await model.retryErrorToast()
        XCTAssertFalse(quick.compose.isDiscarded)
        XCTAssertEqual(quick.compose.savedDraftID, draftID)
        XCTAssertTrue(service.savedDraft(draftID)?.markdown.contains("Revised") == true)
        XCTAssertFalse(offersDiscardUndo(model))
    }

    /// The Retry of a failed Trash, run after Esc and after the same box
    /// was opened again, discards nothing. A cancelled message with
    /// nothing typed stays a draft too.
    func testAnOldTrashRetryDoesNothingInAReopenedBox() async throws {
        for text in ["Original reply", nil] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            let draftID: Int64 = try await cancelledReply(service, model, text: text)
            await model.refreshDrafts()
            await model.openQuickReply(nil)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            service.failDelete(with: RimuError.Storage(message: "disk full"))
            await model.discardQuickReply()
            service.failDelete(with: nil)
            let oldRetry: (@MainActor () async -> Void)? = model.errorRetry
            XCTAssertNotNil(oldRetry)

            model.closeQuickReply()
            await model.openQuickReply(nil)
            XCTAssertTrue(model.reader.quickReply === quick)
            XCTAssertTrue(quick.isOpen)
            await oldRetry?()
            await quick.compose.saveNow()
            XCTAssertFalse(quick.compose.isDiscarded, text ?? "nothing typed")
            XCTAssertNotNil(service.savedDraft(draftID), text ?? "nothing typed")
            XCTAssertFalse(offersDiscardUndo(model))
        }
    }

    /// Cancel's list of drafts was read before the draft was discarded
    /// and returns after: the draft does not come back into the list,
    /// and "Draft discarded" stays, with no Undo of Cancel.
    func testAnOlderListDoesNotBringBackADiscardedDraft() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply, to: 3)
        try XCTUnwrap(model.reader.quickReply).setUserText("Original reply")
        await model.sendQuickReply()
        let outboxID: Int64 = try onlyQueued(service).id
        await model.outbox.refresh()
        model.undo.dismiss()
        await model.queuedRefreshTask?.value
        model.reader.quickReply = nil

        service.draftsReturnDelay = 0.4
        let cancelling: Task<Void, Never> = Task { @MainActor in await model.cancelOutgoing(outboxID) }
        // The first list comes from the refresh of everything, the second is Cancel's own.
        try await QuickReplyFixtures.waitUntil { !model.drafts.isEmpty }
        let draftID: Int64 = try XCTUnwrap(model.drafts.first?.id)
        try await Task.sleep(for: .milliseconds(80))
        service.draftsReturnDelay = 0
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        await window.discard()
        await model.refreshDrafts()
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertTrue(offersDiscardUndo(model))

        await cancelling.value
        XCTAssertTrue(model.drafts.isEmpty, "the older list is not used")
        XCTAssertFalse(offersCancelUndo(draftID, in: model))
        guard case .draftDiscarded = model.undo.offer?.kind else {
            return XCTFail("the undo of the discard was replaced")
        }
    }

    /// Undo on the bar while the draft's editor has not placed an image
    /// yet: nothing is queued, the reason is said and the offer comes
    /// back with it. Once the image is placed the same Undo queues the
    /// message, once, and no word of the failure is left.
    func testUndoOnTheBarWaitsForAnImageAndCanBeTriedAgain() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let draftID: Int64 = try await cancelledReply(service, model)
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        window.additionWait = .milliseconds(50)
        model.notice = "Unrelated"
        window.insertInlineImage(IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3])))

        await model.undoFromBar()
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0, "nothing is queued")
        XCTAssertEqual(window.phase, .editing)
        XCTAssertEqual(model.undo.offer?.label, "Undo failed: \(ComposeModel.stillAdding)", "the bar says why")
        XCTAssertEqual(model.notice, "Unrelated")
        guard case .outgoingCancelled(let offered, _) = model.undo.offer?.kind else {
            return XCTFail("the offer is not back")
        }
        XCTAssertEqual(offered, draftID)

        let reference: String = try XCTUnwrap(window.pendingInsertion)
        window.setMarkdown(window.draft.markdown + reference)
        window.insertionHandled()
        await model.undoFromBar()
        let text: String = try onlyQueuedText(service)
        XCTAssertTrue(text.contains(reference), text)
        XCTAssertNil(service.savedDraft(draftID), "the draft is the message now")
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.notice, "Unrelated")
    }
}
