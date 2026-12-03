import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// The quick reply's states board: a send without recipients, a failed
/// save, discard with undo (also from a compose window), over the fake
/// service (which never sends anything).
@MainActor
final class QuickReplyStatesTests: XCTestCase {
    /// A fake with one account (with a signature) and one read conversation
    /// of messages 1...3 (1 is the newest) in its inbox.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        return service
    }

    /// A model over the fake with the conversation open.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero,
            autosaveDelay: .seconds(3600)
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return model
    }

    // MARK: Errors

    /// Send without recipients sends nothing, keeps the box open in its
    /// "Add a recipient" state and moves the caret to the address input;
    /// adding a recipient ends the state.
    func testSendWithoutRecipientsFlagsTheRow() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("FYI")
        let requests: Int = quick.recipientFocusRequests

        await model.sendQuickReply()

        XCTAssertTrue(service.sentDrafts.isEmpty, "nothing is sent")
        XCTAssertTrue(quick.isOpen)
        XCTAssertTrue(quick.compose.needsRecipient)
        XCTAssertEqual(quick.recipientFocusRequests, requests + 1, "the caret moves to the address input")

        quick.compose.typeAddress("", in: .to)
        XCTAssertTrue(quick.compose.needsRecipient, "an input re-reporting its empty text keeps the state")

        quick.compose.setTyping("anna@example.org", in: .to)
        XCTAssertTrue(quick.compose.commitTyping(in: .to))
        XCTAssertFalse(quick.compose.needsRecipient, "back to normal once a recipient is added")
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.label), ["anna@example.org"])
    }

    /// An invalid address does not become a chip: Return does nothing.
    func testInvalidAddressStaysTyped() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.forward)
        let compose: ComposeModel = try XCTUnwrap(model.reader.quickReply).compose
        compose.setTyping("not an address", in: .to)
        XCTAssertFalse(compose.commitTyping(in: .to))
        XCTAssertTrue(compose.chips(in: .to).isEmpty)
        XCTAssertEqual(compose.typing(in: .to), "not an address")
        XCTAssertFalse(compose.commitTyping(in: .to), "an empty input adds nothing either")
    }

    /// A failed save shows "Couldn't save the draft" with Retry; the box
    /// keeps its text, and Retry saves it.
    func testSaveFailureShowsTheToastAndRetrySaves() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hello")
        service.failSave(with: KitteError.Storage(message: "disk full"))

        await quick.compose.saveNow()

        XCTAssertEqual(model.errorToast, .draftNotSaved)
        XCTAssertEqual(model.errorToast?.message, "Couldn't save the draft")
        XCTAssertEqual(model.errorToast?.action, "Retry")
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(quick.userText, "Hello")

        service.failSave(with: nil)
        await model.retryErrorToast()
        XCTAssertNil(model.errorToast)
        XCTAssertEqual(service.savedDraftCount, 1)
    }

    /// Esc whose save fails opens the box again with its text.
    func testEscapeWithAFailedSaveKeepsTheBoxOpen() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hello")
        service.failSave(with: KitteError.Storage(message: "disk full"))

        model.closeQuickReply()

        try await waitUntil { model.errorToast == .draftNotSaved && quick.isOpen }
        XCTAssertEqual(quick.userText, "Hello")
    }

    /// A compose window's failed save stays in its own bottom bar (no toast).
    func testComposeWindowSaveFailureHasNoToast() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        model.composeNew()
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        compose.setSubject("Hi")
        service.failSave(with: KitteError.Storage(message: "disk full"))
        await compose.saveNow()
        XCTAssertNotNil(compose.saveError)
        XCTAssertNil(model.errorToast)
    }

    // MARK: Discard

    /// The trash closes the box to idle, deletes the saved draft and offers
    /// "Draft discarded"; Undo brings the box back with everything.
    func testDiscardAndUndoRestoreTheBox() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.replyAll)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Draft text")
        await quick.compose.saveNow()
        XCTAssertEqual(service.savedDraftCount, 1)
        let markdown: String = quick.compose.draft.markdown

        await model.discardQuickReply()

        XCTAssertFalse(quick.isOpen)
        XCTAssertFalse(quick.isEditing)
        XCTAssertNil(quick.firstLine, "the idle row shows the placeholder")
        XCTAssertEqual(service.savedDraftCount, 0, "the saved draft is deleted")
        XCTAssertEqual(model.undo.offer?.label, "Draft discarded")
        await model.refreshDrafts()
        XCTAssertNil(model.savedQuickReplyLine(threadID: 100))

        await model.perform(.undo)

        XCTAssertTrue(quick.isOpen, "undo reopens the box")
        XCTAssertTrue(quick.isEditing)
        XCTAssertEqual(quick.mode, .replyAll)
        XCTAssertEqual(quick.userText, "Draft text")
        XCTAssertEqual(quick.compose.draft.markdown, markdown)
        XCTAssertEqual(service.savedDraftCount, 1, "saved again")
        XCTAssertTrue(model.compose.pendingOpen.isEmpty, "no compose window")
    }

    /// After a discard, `r` starts a fresh reply rather than the discarded one.
    func testReplyAfterDiscardStartsFresh() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Old")
        await model.discardQuickReply()
        await model.perform(.reply)
        let fresh: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertFalse(fresh === quick)
        XCTAssertEqual(fresh.userText, "")
    }

    /// A compose window's trash discards without asking and offers the same
    /// undo, which reopens the window with the draft.
    func testComposeDiscardOffersUndo() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        model.composeNew()
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        compose.setSubject("Plans")
        await compose.saveNow()

        await compose.discard()
        model.compose.windowClosed(compose.id)

        XCTAssertTrue(compose.isDiscarded)
        XCTAssertEqual(service.savedDraftCount, 0)
        XCTAssertEqual(model.undo.offer?.label, "Draft discarded")
        XCTAssertNotNil(model.compose.model(for: compose.id), "kept for the undo")

        await model.perform(.undo)

        XCTAssertFalse(compose.isDiscarded)
        XCTAssertEqual(model.compose.pendingOpen, [compose.id])
        XCTAssertEqual(compose.draft.subject, "Plans")
        XCTAssertEqual(service.savedDraftCount, 1)
    }

    /// The new undo kind and toast are handled everywhere.
    func testDiscardOfferStyle() {
        let offer: UndoOffer = UndoOffer(kind: .draftDiscarded(draftID: UUID()), label: "Draft discarded")
        XCTAssertFalse(offer.isSend)
        XCTAssertNil(offer.messageID)
        XCTAssertEqual(UndoToastStyle(offer: offer).icon, .check)
        XCTAssertFalse(UndoToastStyle.showsInSettings(offer))
    }

    // MARK: Mode menu

    /// The menu opens on the current mode; arrows move the highlight and stop
    /// at the ends; the current row is selected, the highlighted one hovers.
    func testModeMenuHighlight() {
        var menu: QuickReplyModeMenu = QuickReplyModeMenu(current: .replyAll)
        XCTAssertEqual(menu.highlighted, .replyAll)
        XCTAssertEqual(menu.fill(of: .replyAll), .selected)
        XCTAssertEqual(menu.fill(of: .reply), .none)
        menu.move(by: 1)
        XCTAssertEqual(menu.highlighted, .forward)
        XCTAssertEqual(menu.fill(of: .forward), .hover)
        menu.move(by: 1)
        XCTAssertEqual(menu.highlighted, .forward, "stops at the end")
        menu.move(by: -5)
        XCTAssertEqual(menu.highlighted, .reply)
        menu.highlight(.replyAll)
        XCTAssertEqual(menu.fill(of: .replyAll), .selected, "the current mode stays selected")
        XCTAssertEqual(QuickReplyMode.allCases.map(\.key), ["r", "a", "f"])
    }

    /// Return on the highlighted row switches the mode and closes the menu;
    /// Esc closes it without changing anything.
    func testModeMenuChoosesAndCloses() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.toggleModeMenu()
        XCTAssertEqual(quick.modeMenu?.current, .reply)
        quick.moveModeHighlight(by: 1)
        await model.chooseQuickReplyMode()
        XCTAssertNil(quick.modeMenu)
        XCTAssertEqual(quick.mode, .replyAll)

        quick.toggleModeMenu()
        quick.moveModeHighlight(by: 1)
        quick.closeModeMenu()
        XCTAssertNil(quick.modeMenu)
        XCTAssertEqual(quick.mode, .replyAll)

        quick.toggleModeMenu()
        await model.chooseQuickReplyMode(.forward)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertNil(quick.modeMenu)
    }

    /// Wait for a condition on the main actor, up to two seconds.
    ///
    /// - Parameter condition: The condition.
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
