import RimuCore
import XCTest

@testable import RimuUI

/// A reply carries the message it answers whole, apart from its text, as a
/// forward does: the compose window shows it in a card captioned "Original
/// message", the signature goes by the account's placement around it, and
/// templates still read the answered message.
@MainActor
final class ReplyOriginalTests: XCTestCase {
    /// A fake with one conversation whose replies carry their original.
    ///
    /// - Parameter atEnd: Whether the account places its signature at the very end.
    /// - Returns: The fake.
    private func service(atEnd: Bool = false) -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        let options: SignatureChoices = SignatureChoices(
            onNew: true, onReplies: true, onForwards: true, position: atEnd ? .atEnd : .afterText)
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb", signatureOptions: options)
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.setRepliesCarryOriginal(true)
        return service
    }

    /// A compose window's model for a reply to message 3.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model.
    private func reply(_ service: FakeMailService) throws -> ComposeModel {
        let accounts: [AccountInfo] = try service.accounts()
        let info: DraftInfo = try service.replyDraft(messageId: 3, replyAll: false)
        let draft: ComposeDraft = ComposeDraft.answering(
            info, signature: accounts[0].draftSignature(for: DraftKind.reply.layout(originalApart: info.quoted != nil)))
        return ComposeModel(
            draft: draft, accounts: accounts, initialFocus: .body, service: service, autosaveDelay: .seconds(3600))
    }

    /// A reply or forward is laid out as a forward while it carries its
    /// original apart, else as a reply, whose text holds the signature.
    func testAnAnswerWithItsOriginalApartIsLaidOutAsAForward() {
        XCTAssertEqual(DraftKind.new.layout(originalApart: false), .new)
        XCTAssertEqual(DraftKind.reply.layout(originalApart: false), .reply)
        XCTAssertEqual(DraftKind.forward.layout(originalApart: false), .reply)
        XCTAssertEqual(DraftKind.reply.layout(originalApart: true), .forward)
        XCTAssertEqual(DraftKind.forward.layout(originalApart: true), .forward)
        XCTAssertEqual(DraftKind.new.layout(originalApart: true), .new)
    }

    /// The reply stays a reply; its text holds the typing space and the signature only.
    func testTheReplysTextHoldsNoQuote() throws {
        let model: ComposeModel = try reply(service())
        XCTAssertEqual(model.draft.kind, .reply)
        XCTAssertEqual(model.draft.textKind, .forward)
        XCTAssertEqual(model.draft.markdown, "\n\n-- \nGleb")
        XCTAssertEqual(model.draft.quoted, FakeMailService.replyOriginal(of: 3))
        XCTAssertNil(model.signatureAfterOriginal)
    }

    /// Signed at the very end, the signature stays out of the text: the core
    /// adds it after the original, and the window shows it there.
    func testASignatureAtTheVeryEndGoesAfterTheOriginal() throws {
        let model: ComposeModel = try reply(service(atEnd: true))
        XCTAssertEqual(model.draft.markdown, "\n\n")
        XCTAssertEqual(model.signatureAfterOriginal, "Gleb")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "\n\n")
        XCTAssertNil(model.signatureAfterOriginal)
        model.setAddsSignature(true)
        XCTAssertEqual(model.signatureAfterOriginal, "Gleb")
    }

    /// Unticking and ticking "Add signature" takes the block out of the text and puts it back.
    func testTheCheckboxWritesTheSignatureAfterTheText() throws {
        let model: ComposeModel = try reply(service())
        model.setMarkdown("Thanks!\n\n-- \nGleb")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "Thanks!")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Thanks!\n\n-- \nGleb")
    }

    /// The card is rendered for the answered message and captioned "Original message".
    func testTheCardIsCaptionedOriginalMessage() async throws {
        let service: FakeMailService = service()
        let model: ComposeModel = try reply(service)
        await model.renderQuoted()
        let rendering: QuotedRendering = try XCTUnwrap(model.shownQuotedRendering)
        XCTAssertEqual(service.renderedQuoted.last?.forwardOf, 3, "the answered message's sender decides about remote content")
        XCTAssertEqual(rendering.rendered.kind, .replied)
        XCTAssertTrue(rendering.caption.hasPrefix("Original message · "), rendering.caption)
    }

    /// The caption leads by the kind of original.
    func testTheCaptionLeadsByKind() {
        XCTAssertEqual(ForwardedCaption.text(kind: .replied, sender: "Anna Petrova", date: nil), "Original message · Anna Petrova")
        XCTAssertEqual(ForwardedCaption.text(kind: .forwarded, sender: "Anna Petrova", date: nil), "Forwarded message · Anna Petrova")
        XCTAssertEqual(ForwardedCaption.text(kind: .replied, sender: "", date: nil), "Original message")
    }

    /// "Remove" drops the original; the reply then sends its own text only.
    func testRemoveDropsTheOriginal() throws {
        let model: ComposeModel = try reply(service(atEnd: true))
        model.removeQuotedOriginal()
        XCTAssertNil(model.draft.quoted)
        XCTAssertEqual(model.draft.kind, .reply)
        XCTAssertEqual(model.draft.markdown, "\n\n\n\n-- \nGleb", "the signature the core would have added is written")
        XCTAssertEqual(model.draft.info().inReplyTo, 3)
    }

    /// The draft goes to the core with its original and the message it answers.
    func testTheDraftIsSentWithItsOriginal() throws {
        let info: DraftInfo = try reply(service()).draft.info()
        XCTAssertEqual(info.inReplyTo, 3)
        XCTAssertNil(info.forwardOf)
        XCTAssertEqual(info.quoted, FakeMailService.replyOriginal(of: 3))
    }

    /// The quick reply box starts empty, with the original carried by its draft.
    func testAQuickReplyCarriesTheOriginal() async throws {
        let service: FakeMailService = service()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply)
        XCTAssertEqual(quick.userText, "")
        XCTAssertEqual(quick.compose.draft.markdown, "\n\n-- \nGleb")
        XCTAssertEqual(quick.compose.draft.quoted, FakeMailService.replyOriginal(of: quick.targetID))
        quick.setUserText("Sounds good.")
        XCTAssertEqual(quick.compose.draft.markdown, "Sounds good.\n\n-- \nGleb")
        XCTAssertEqual(quick.compose.draft.info().quoted, FakeMailService.replyOriginal(of: quick.targetID))
    }

    /// A template's fields read the answered message from the carried original.
    func testTheAnsweredMessageIsReadFromTheOriginal() {
        XCTAssertEqual(TemplateFilling.quotedMessage(in: FakeMailService.replyOriginal(of: 3).text), "quoted 3")
    }

    /// The Outbox captions a waiting reply's original "Original message".
    func testTheOutboxCaptionsAReplysOriginal() {
        let message: OutgoingMessage = OutgoingMessage(
            document: "<p>Thanks</p>", to: [], cc: [], bcc: [], attachments: [], quotedDocument: "<p>quoted</p>",
            quotedKind: .replied, quotedNeedsLightPaper: false, quotedSender: "Anna Petrova", quotedDate: nil)
        XCTAssertEqual(
            OutgoingBody(message: message, activeSet: BuiltInThemes.arctic.light, darkening: true).caption, "Original message · Anna Petrova")
    }
}
