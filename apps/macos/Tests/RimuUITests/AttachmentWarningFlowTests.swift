import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The missing attachment warning in the app: the quick reply, Zen's key,
/// undo send, the setting, and the sends it never checks.
@MainActor
final class AttachmentWarningFlowTests: XCTestCase {
    /// What VoiceOver was told during the test.
    private var announced: [String] = []
    /// The announcer before the test.
    private var savedPost: (@MainActor (String) -> Void)?

    override func setUp() async throws {
        announced = []
        savedPost = Announcer.post
        Announcer.post = { [weak self] text in self?.announced.append(text) }
    }

    override func tearDown() async throws {
        if let savedPost {
            Announcer.post = savedPost
        }
    }

    /// A model over a fake with one account and an inbox, nothing debounced.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model, loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero,
            autosaveDelay: .seconds(3600)
        )
        await model.loadInitialState()
        return model
    }

    /// A fake with one account and messages 1 and 2 in its inbox.
    ///
    /// - Returns: The fake, finding "attached".
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 12, accountID: 1, name: "Drafts", kind: .drafts)
        service.addMessages([1, 2], to: 10)
        service.attachmentMentions.findAttached()
        return service
    }

    /// Open a new compose window's draft, addressed, with a clock the test moves.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - clock: The clock.
    /// - Returns: The draft.
    private func newDraft(in model: AppModel, clock: AttachmentTestClock) async throws -> ComposeModel {
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        draft.attachmentWarning.now = { clock.instant }
        draft.attachmentWarning.reducesMotion = { false }
        draft.attachmentWarning.debounce = .zero
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Plan")
        return draft
    }

    /// The quick reply checks only what was typed in the box, holds Send
    /// back once ("Send Anyway"), stays open, and the next press sends.
    func testQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.attachmentMentions.findAttached()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let clock: AttachmentTestClock = AttachmentTestClock()
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.compose.attachmentWarning.now = { clock.instant }
        quick.compose.attachmentWarning.reducesMotion = { false }
        quick.setUserText("The plan is attached.")

        await model.sendQuickReply()

        XCTAssertTrue(quick.isOpen, "the box stays")
        XCTAssertTrue(quick.isEditing)
        XCTAssertEqual(quick.compose.attachmentWarning.sendTitle, "Send Anyway")
        XCTAssertEqual(quick.compose.attachmentWarning.effects, 1, "the box glows")
        XCTAssertTrue(service.sentDrafts.isEmpty)
        let call = try XCTUnwrap(service.attachmentMentions.calls.last)
        XCTAssertEqual(call.markdown, "The plan is attached.", "only the user's text, not the quote or signature")
        XCTAssertNil(call.signature)
        XCTAssertEqual(announced, ["You wrote “attached”, but no file is attached."])

        clock.advance(.milliseconds(500))
        await model.sendQuickReply()

        XCTAssertEqual(service.sentDrafts.count, 1)
        XCTAssertFalse(quick.isOpen)
    }

    /// Moved into a compose window (⌘O), the draft's whole text is read.
    func testFullEditorReadsTheWholeText() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Thanks")
        XCTAssertEqual(quick.compose.attachmentCheckInput.text, "Thanks")

        model.openQuickReplyInFullEditor()

        XCTAssertEqual(quick.compose.attachmentCheckInput.text, quick.compose.draft.markdown)
        XCTAssertEqual(quick.compose.attachmentCheckInput.signature, "Gleb", "the signature is named for the core")
    }

    /// Zen's key: ⌘Return is refused once, then sends.
    func testZenKey() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let clock: AttachmentTestClock = AttachmentTestClock()
        let draft: ComposeModel = try await newDraft(in: model, clock: clock)
        draft.toggleZen()
        draft.setMarkdown("Plan attached.")

        XCTAssertEqual(draft.handle(.send), .handled)
        try await QuickReplyFixtures.waitUntil { draft.attachmentWarning.isRefused }
        XCTAssertTrue(service.sentDrafts.isEmpty)
        XCTAssertEqual(draft.attachmentWarning.effects, 1, "the window shakes")

        clock.advance(.milliseconds(450))
        XCTAssertEqual(draft.handle(.send), .handled)
        try await QuickReplyFixtures.waitUntil { draft.phase != .editing }
        try await QuickReplyFixtures.waitUntil { service.sentDrafts.count == 1 }
    }

    /// A send taken back with Undo, edited and sent again is checked again.
    func testUndoSendThenEditChecksAgain() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 30
        let clock: AttachmentTestClock = AttachmentTestClock()
        let draft: ComposeModel = try await newDraft(in: model, clock: clock)
        draft.setMarkdown("Plan attached.")
        _ = await draft.send()
        clock.advance(.seconds(1))
        let sent: Int64? = await draft.send()
        XCTAssertNotNil(sent)

        await model.perform(.undo)
        let reopened: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(reopened.phase, .editing)
        reopened.attachmentWarning.now = { clock.instant }
        reopened.setMarkdown("Plan attached, v2.")
        let again: Int64? = await reopened.send()

        XCTAssertNil(again, "checked again")
        XCTAssertTrue(reopened.attachmentWarning.isRefused)
        XCTAssertEqual(service.sentDrafts.count, 1)
    }

    /// The switch in Settings: off hides the line and ends a refusal at
    /// once; on checks the open draft again.
    func testTheSwitch() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        XCTAssertTrue(model.general.warnsAboutMissingAttachments)
        let clock: AttachmentTestClock = AttachmentTestClock()
        let draft: ComposeModel = try await newDraft(in: model, clock: clock)
        draft.setMarkdown("Plan attached.")
        await draft.attachmentWarning.checkTask?.value
        XCTAssertNotNil(draft.attachmentWarning.line)
        _ = await draft.send()
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send Anyway")

        model.setWarnsAboutMissingAttachments(false)

        XCTAssertNil(draft.attachmentWarning.line)
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send")
        XCTAssertFalse(model.general.warnsAboutMissingAttachments)

        model.setWarnsAboutMissingAttachments(true)
        await draft.attachmentWarning.checkTask?.value
        XCTAssertNotNil(draft.attachmentWarning.line, "checked again")
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send", "the refusal stays ended")

        model.setWarnsAboutMissingAttachments(false)
        let queued: Int64? = await draft.send()
        XCTAssertNotNil(queued, "off: sent at once")
    }

    /// A draft that opens with the word in it shows the line after the debounce.
    func testADraftOpenedWithTheWord() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let start: ComposeDraft = ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Plan", markdown: "Plan attached.")
        let draft: ComposeModel = model.makeComposeModel(start, focus: .body)
        XCTAssertNil(draft.attachmentWarning.line)
        // The default debounce is a second.
        await draft.attachmentWarning.checkTask?.value
        XCTAssertEqual(draft.attachmentWarning.line, "You wrote “attached”, but no file is attached.")
    }

    /// Sends that do not go through a draft's Send are never checked: the
    /// unsubscribe email, an invitation's answer, Retry, and the undo of
    /// Cancel in the Outbox.
    func testAutomaticSendsAreNotChecked() async throws {
        // Unsubscribe email.
        let unsubscribe: FakeMailService = makeService()
        unsubscribe.attachmentMentions.setRule { _, _ in "attached" }
        let offer: UnsubscribeOffer = UnsubscribeOffer(
            sender: "hello@northside.example", ownAddress: "gleb@work.example",
            method: .email(address: "leave@northside.example"), senderVerified: true)
        unsubscribe.setUnsubscribeOffer(offer, for: 1)
        let model1: AppModel = await makeModel(unsubscribe)
        await model1.unsubscribe.loadOffer(for: 1)
        var row1: MessageRow = FakeMailService.row(id: 1, read: true)
        row1.mailboxId = 10
        await model1.unsubscribe(from: row1, in: model1.reader)
        XCTAssertEqual(unsubscribe.unsubscribeDelays.count, 1, "queued")
        XCTAssertTrue(unsubscribe.attachmentMentions.calls.isEmpty)

        // An invitation's answer.
        let invite: FakeMailService = makeService()
        invite.attachmentMentions.setRule { _, _ in "attached" }
        invite.setInviteCard(
            RimuUI.InviteCard(
                title: "Review", start: .allDay(year: 2026, month: 12, day: 2), end: nil, location: nil,
                organizerName: "Anna Petrova", guestNames: [], youAreGuest: true, state: .unanswered),
            for: 1)
        invite.setInviteReply(organizer: "Anna Petrova", previous: nil)
        let model2: AppModel = await makeModel(invite)
        await model2.invites.loadCard(for: 1)
        await model2.answerInvite(.accepted, for: row1, in: model2.reader)
        XCTAssertEqual(invite.inviteAnswers.count, 1, "queued")
        XCTAssertTrue(invite.attachmentMentions.calls.isEmpty)

        // Retry, and Cancel's undo, in the Outbox.
        let outbox: FakeMailService = makeService()
        outbox.attachmentMentions.setRule { _, _ in "attached" }
        let anna: Person = Person(name: "Anna Petrova", email: "anna@example.com")
        outbox.addOutboxEntry(id: 32, accountID: 1, subject: "Old", to: [anna], queuedAt: 1_700_000_000)
        outbox.addOutboxEntry(
            id: 31, accountID: 1, subject: "Refused", to: [anna], status: .failed, error: "550", attempts: 1,
            queuedAt: 1_700_000_100, lastAttempt: 1_700_000_200)
        let model3: AppModel = await makeModel(outbox)
        await model3.outbox.refresh()
        await model3.select(.outbox)
        model3.outbox.select(31)
        await model3.cancelOutgoing(31)
        XCTAssertEqual(model3.undo.offer?.label, "Moved to Drafts")
        await model3.undoFromBar()
        XCTAssertEqual(outbox.sentDrafts.last?.subject, "Refused", "sent again")
        await model3.retryOutgoing(32)
        await model3.delivery.waitUntilIdle()
        XCTAssertTrue(outbox.calls.contains("retrySend"))
        XCTAssertTrue(outbox.attachmentMentions.calls.isEmpty)
    }
}
