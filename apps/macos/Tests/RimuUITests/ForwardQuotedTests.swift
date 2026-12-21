import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A forward's HTML original kept apart from the Markdown
/// (`ComposeDraft.quoted`): the draft mapping, the inline images the quoted
/// HTML references, removing the original, the quick reply's modes and
/// saved drafts, the "Forwarded original" card of the compose window and
/// what the Outbox pane draws.
@MainActor
final class ForwardQuotedTests: XCTestCase {
    /// A quoted pair whose HTML shows the given content ids as images.
    ///
    /// - Parameter cids: The content ids.
    /// - Returns: The pair.
    private func quoted(showing cids: [String]) -> QuotedOriginal {
        let images: String = cids.map { "<img src=\"\(FakeMailService.cidReference($0))\">" }.joined()
        return QuotedOriginal(html: "<div>Forwarded message</div><p>Hello</p>\(images)", text: "Forwarded message\nHello")
    }

    /// A compose model over a fake with account 1.
    ///
    /// - Parameter draft: The starting draft.
    /// - Returns: The model.
    private func makeCompose(_ draft: ComposeDraft) -> ComposeModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        return ComposeModel(
            draft: draft, accounts: (try? service.accounts()) ?? [], initialFocus: .to, service: service,
            previewDebounce: .zero)
    }

    // MARK: Content ids in the quoted HTML

    /// Whole attribute values are matched and decoded: percent-encoded ids
    /// are found, an id that is a prefix of another is not.
    func testQuotedContentIDMatching() {
        let html: String = #"<p>x</p><img src="cid:logo%40shop.example"><img alt="a" src="cid:ab"><td background="cid:b%2Fg%2b1">"#
        XCTAssertEqual(QuotedInlineImages.contentIDs(in: html), ["logo@shop.example", "ab", "b/g+1"])
        XCTAssertTrue(QuotedInlineImages.references("logo@shop.example", in: html))
        XCTAssertTrue(QuotedInlineImages.references("ab", in: html))
        XCTAssertFalse(QuotedInlineImages.references("a", in: html), "a prefix of another id")
        XCTAssertFalse(QuotedInlineImages.references("logo", in: html))
        XCTAssertFalse(QuotedInlineImages.references("b", in: html))
        XCTAssertTrue(QuotedInlineImages.references("b/g+1", in: html), "hex digits in either case")
        XCTAssertFalse(QuotedInlineImages.references("x", in: "<p>cid:x</p>"), "only attribute values count")
        XCTAssertTrue(QuotedInlineImages.contentIDs(in: "").isEmpty)
    }

    // MARK: Draft mapping

    /// info → `ComposeDraft` → info keeps the quoted pair, and the content
    /// ids of the images the quoted HTML or the Markdown shows.
    func testDraftRoundTripKeepsQuotedAndItsInlineImages() {
        let pair: QuotedOriginal = quoted(showing: ["logo@shop.example", "ab"])
        let info: DraftInfo = DraftInfo(
            accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Fwd: Offer",
            markdown: "Look\n\n![pic](cid:mine@rimu)", inReplyTo: nil, forwardOf: 7,
            attachments: [
                DraftFile(filename: "logo.png", mime: "image/png", data: Data([1]), inlineCid: "logo@shop.example"),
                DraftFile(filename: "ab.png", mime: "image/png", data: Data([2]), inlineCid: "ab"),
                DraftFile(filename: "a.png", mime: "image/png", data: Data([3]), inlineCid: "a"),
                DraftFile(filename: "mine.png", mime: "image/png", data: Data([4]), inlineCid: "mine@rimu"),
                DraftFile(filename: "notes.txt", mime: "text/plain", data: Data([5]), inlineCid: nil),
            ],
            quoted: pair)

        let draft: ComposeDraft = ComposeDraft(info: info)
        XCTAssertEqual(draft.quoted, pair)
        let back: DraftInfo = draft.info()
        XCTAssertEqual(back.quoted, pair)
        XCTAssertEqual(
            back.attachments.map(\.inlineCid), ["logo@shop.example", "ab", nil, "mine@rimu", nil],
            "kept while the quoted HTML or the Markdown references it; \"a\" is referenced by neither")
        XCTAssertEqual(back.forwardOf, 7)

        XCTAssertEqual(
            draft.listedAttachments.map(\.filename), ["a.png", "mine.png", "notes.txt"],
            "images the original shows have no chip")
        XCTAssertTrue(draft.showsInline(draft.attachments[0]))
        XCTAssertFalse(draft.showsInline(draft.attachments[2]))
        XCTAssertTrue(draft.showsInline(draft.attachments[3]))

        var other: ComposeDraft = draft
        other.quoted = nil
        XCTAssertNotEqual(draft, other, "the quoted pair is part of the draft's equality")
        XCTAssertNil(ComposeDraft(accountID: 1).quoted)
        XCTAssertNil(ComposeDraft(accountID: 1).info().quoted)
    }

    // MARK: Remove

    /// Removing the quoted original drops it and the images only it showed.
    func testRemoveQuotedOriginal() {
        var draft: ComposeDraft = ComposeDraft(accountID: 1, markdown: "Look ![both](cid:both@x)")
        draft.quoted = quoted(showing: ["only@x", "both@x"])
        draft.attachments = [
            ComposeAttachment(filename: "only.png", mime: "image/png", data: Data([1]), inlineCid: "only@x"),
            ComposeAttachment(filename: "both.png", mime: "image/png", data: Data([2]), inlineCid: "both@x"),
            ComposeAttachment(filename: "notes.txt", mime: "text/plain", data: Data([3])),
        ]
        let compose: ComposeModel = makeCompose(draft)
        XCTAssertEqual(compose.draft.listedAttachments.map(\.filename), ["both.png", "notes.txt"])

        compose.removeQuotedOriginal()

        XCTAssertNil(compose.draft.quoted)
        XCTAssertEqual(compose.draft.attachments.map(\.filename), ["both.png", "notes.txt"])
        XCTAssertEqual(compose.draft.markdown, "Look ![both](cid:both@x)")
        XCTAssertEqual(compose.info().attachments.map(\.inlineCid), ["both@x", nil])
        XCTAssertNil(compose.info().quoted)
        XCTAssertFalse(compose.isUntouched)

        let before: ComposeDraft = compose.draft
        compose.removeQuotedOriginal()
        XCTAssertEqual(compose.draft, before, "nothing to remove the second time")
    }

    // MARK: Quick reply

    /// Switching to Forward takes the quoted original and its inline images
    /// from the core's draft; back to Reply clears both. The images never
    /// show as chips and go out with their content ids.
    func testQuickReplyModesCarryAndClearQuoted() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setAttachments([AttachmentFile(filename: "notes.txt", mime: "text/plain", data: Data("hi".utf8))], for: 1)
        service.addForwardInlineImage(messageID: 1, cid: "logo@shop.example", filename: "logo.png")
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hi")
        XCTAssertNil(quick.compose.draft.quoted)

        await model.setQuickReplyMode(.forward)
        XCTAssertEqual(
            quick.compose.draft.quoted?.html,
            #"<div>Forwarded message</div><p>Body 1</p><img src="cid:logo%40shop.example">"#)
        XCTAssertEqual(quick.compose.draft.quoted?.text, "---------- Forwarded message ----------\nBody 1")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nGleb")
        XCTAssertEqual(quick.userText, "Hi")
        XCTAssertEqual(quick.compose.draft.attachments.map(\.filename), ["notes.txt", "logo.png"])
        XCTAssertEqual(quick.compose.draft.listedAttachments.map(\.filename), ["notes.txt"], "no chip for the original's image")
        XCTAssertEqual(quick.compose.info().attachments.map(\.inlineCid), [nil, "logo@shop.example"])

        await model.setQuickReplyMode(.reply)
        XCTAssertNil(quick.compose.draft.quoted, "a reply has no quoted original")
        XCTAssertTrue(quick.compose.draft.attachments.isEmpty, "the forward's files leave with it")
        XCTAssertEqual(quick.userText, "Hi")

        await model.setQuickReplyMode(.forward)
        quick.compose.typeAddress("anna@example.org,", in: .to)
        await model.sendQuickReply()
        let sent: DraftInfo = try XCTUnwrap(service.sentDrafts.last)
        XCTAssertEqual(sent.quoted?.html, #"<div>Forwarded message</div><p>Body 1</p><img src="cid:logo%40shop.example">"#)
        XCTAssertEqual(sent.attachments.map(\.inlineCid), [nil, "logo@shop.example"], "the image goes out inline")
        XCTAssertEqual(sent.markdown, "Hi\n\n-- \nGleb")
        XCTAssertEqual(sent.forwardOf, 1)
    }

    /// A saved quick forward comes back with the quoted pair of the saved
    /// draft, its inline image and the user's text split from the tail.
    func testSavedQuickForwardRestoresQuoted() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addForwardInlineImage(messageID: 1, cid: "logo@shop.example", filename: "logo.png")
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        let pair: QuotedOriginal = try XCTUnwrap(quick.compose.draft.quoted)
        quick.setUserText("See below.")
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertEqual(try service.loadDraft(draftId: draftID).quoted, pair, "saved with the draft")
        XCTAssertEqual(try service.loadDraft(draftId: draftID).attachments.map(\.inlineCid), ["logo@shop.example"])

        model.closeQuickReply()
        await model.refreshDrafts()
        model.reader.dropQuickReply()
        await model.open(1)
        await model.loadSavedQuickReply(in: model.reader)

        let restored: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(restored.mode, .forward)
        XCTAssertEqual(restored.compose.draft.quoted, pair)
        XCTAssertEqual(restored.userText, "See below.", "split from the tail, which is the signature only")
        XCTAssertTrue(restored.hasTail)
        XCTAssertEqual(restored.compose.draft.markdown, "See below.\n\n-- \nGleb")
        XCTAssertTrue(restored.compose.draft.listedAttachments.isEmpty)
        XCTAssertEqual(restored.compose.info().attachments.map(\.inlineCid), ["logo@shop.example"])
    }

    /// A forward's tail without a signature is the two typing lines, and a
    /// saved draft still splits back on it.
    func testForwardTailWithoutSignature() {
        let tail: String = QuickReplyText.tail(original: "\n\n", signature: DraftSignature(text: "", position: .afterText))
        XCTAssertEqual(tail, "\n\n")
        XCTAssertEqual(QuickReplyText.userPart(of: QuickReplyText.join(user: "Hi", tail: tail), tail: tail), "Hi")
        XCTAssertEqual(QuickReplyText.tail(original: "\n\n", signature: DraftSignature(text: "Gleb", position: .afterText)), "\n\n-- \nGleb")
    }

    // MARK: Service

    /// The service renders quoted HTML for display.
    func testRenderQuotedGoesThroughTheService() throws {
        let service: FakeMailService = FakeMailService()
        let rendered: QuotedDocument = try service.renderQuoted(html: #"<img src="cid:a%40b.c">"#, forwardOf: 4)
        XCTAssertEqual(rendered.document, #"<html><body><img src="rimu-cid:a%40b.c"></body></html>"#)
        XCTAssertFalse(rendered.needsLightPaper)
        XCTAssertEqual(rendered.sender, "", "the message is not known")
        XCTAssertNil(rendered.date)
        XCTAssertEqual(service.renderedQuoted.map(\.html), [#"<img src="cid:a%40b.c">"#])
        XCTAssertEqual(service.renderedQuoted.map(\.forwardOf), [4])
        XCTAssertTrue(service.calls.contains("renderQuoted"))
    }

    // MARK: The "Forwarded original" card

    /// The caption names the sender and the date; an unknown part is left
    /// out with its separator.
    func testForwardedCaption() {
        let date: Int64 = 1_796_023_800
        let shown: String = MessageFormatting.dayAndTime(date)
        XCTAssertTrue(shown.contains(", "), "day, then time")
        XCTAssertEqual(MessageFormatting.dayAndTime(nil), "")
        XCTAssertEqual(
            ForwardedCaption.text(kind: .forwarded, sender: "Northside Roasters", date: date), "Forwarded message · Northside Roasters · \(shown)")
        XCTAssertEqual(ForwardedCaption.text(kind: .forwarded, sender: "Northside Roasters", date: nil), "Forwarded message · Northside Roasters")
        XCTAssertEqual(ForwardedCaption.text(kind: .forwarded, sender: "", date: date), "Forwarded message · \(shown)")
        XCTAssertEqual(ForwardedCaption.text(kind: .forwarded, sender: "  ", date: nil), "Forwarded message")
        XCTAssertEqual(ForwardedCaption.removeTitle, "Remove")
    }

    /// Which card a rendered original gets: paper only for light-only HTML
    /// in a dark colour set with darkening off; the compose window
    /// otherwise draws the bordered card (also around a darkened original),
    /// the Outbox none.
    func testForwardedOriginalStyles() {
        let dark: ColorSet = BuiltInThemes.arctic.dark
        let light: ColorSet = BuiltInThemes.arctic.light
        XCTAssertEqual(ForwardedOriginalStyle.compose(activeSet: dark, needsLightPaper: true, darkening: false), .paper)
        XCTAssertEqual(ForwardedOriginalStyle.compose(activeSet: dark, needsLightPaper: true, darkening: true), .bordered)
        XCTAssertEqual(ForwardedOriginalStyle.compose(activeSet: dark, needsLightPaper: false, darkening: false), .bordered)
        XCTAssertEqual(ForwardedOriginalStyle.compose(activeSet: light, needsLightPaper: true, darkening: false), .bordered)
        XCTAssertEqual(ForwardedOriginalStyle.compose(activeSet: light, needsLightPaper: false, darkening: false), .bordered)
        for treatment: BodyTreatment in BodyTreatment.allCases {
            let expected: ForwardedOriginalStyle
            switch treatment {
            case .paper:
                expected = .paper
            case .asIs, .darkened:
                expected = .bordered
            }
            XCTAssertEqual(ForwardedOriginalStyle.compose(treatment: treatment), expected)
        }
        XCTAssertEqual(ForwardedOriginalStyle.outbox(onPaper: true), .paper)
        XCTAssertEqual(ForwardedOriginalStyle.outbox(onPaper: false), .plain)
        for style in ForwardedOriginalStyle.allCases {
            XCTAssertEqual(style.isPaper, style == .paper)
        }
        XCTAssertEqual(ComposeForwardedOriginal.maxHeight(inPane: 478), 202, "the editor keeps half of the shared space")
        XCTAssertEqual(ComposeForwardedOriginal.maxHeight(inPane: 40), 0)
    }

    /// The compose window's card: the forward's original is rendered by the
    /// core with its sender and date, rendered again when the quoted HTML
    /// changes, and Remove clears the card with the draft's original.
    func testComposeCardRendersAndRemoves() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addForwardInlineImage(messageID: 1, cid: "logo@shop.example", filename: "logo.png")
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.forward(1)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        let html: String = try XCTUnwrap(compose.draft.quoted?.html)
        XCTAssertNil(compose.shownQuotedRendering, "nothing to show before it is rendered")

        await compose.renderQuoted()
        let rendering: QuotedRendering = try XCTUnwrap(compose.shownQuotedRendering)
        XCTAssertEqual(rendering.html, html)
        XCTAssertTrue(rendering.rendered.document.contains(#"src="rimu-cid:logo%40shop.example""#))
        XCTAssertTrue(rendering.caption.hasPrefix("Forwarded message · "), rendering.caption)
        XCTAssertEqual(rendering.caption, ForwardedCaption.text(kind: .forwarded, sender: rendering.rendered.sender, date: rendering.rendered.date))
        XCTAssertFalse(rendering.rendered.sender.isEmpty)
        XCTAssertEqual(service.renderedQuoted.map(\.forwardOf), [1])
        XCTAssertNotNil(compose.inlineImage(cid: "logo@shop.example"), "the card's image comes from the draft")

        await compose.renderQuoted()
        XCTAssertEqual(service.renderedQuoted.count, 1, "the same HTML is not rendered twice")

        var changed: ComposeDraft = compose.draft
        changed.quoted?.html = html + "<p>Other</p>"
        compose.draft = changed
        XCTAssertNil(compose.shownQuotedRendering, "a rendering of other HTML is not shown")
        await compose.renderQuoted()
        XCTAssertEqual(compose.shownQuotedRendering?.html, html + "<p>Other</p>")
        XCTAssertTrue(try XCTUnwrap(compose.shownQuotedRendering).rendered.document.hasSuffix("<p>Other</p></body></html>"))

        compose.removeQuotedOriginal()
        XCTAssertNil(compose.draft.quoted)
        XCTAssertNil(compose.quotedRendering)
        XCTAssertNil(compose.shownQuotedRendering)
        XCTAssertTrue(compose.draft.attachments.isEmpty, "the original's image left with it")
        await compose.renderQuoted()
        XCTAssertNil(compose.quotedRendering)
        XCTAssertEqual(service.renderedQuoted.count, 2)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A rendering that arrives after Remove is dropped.
    func testLateRenderingIsDroppedAfterRemove() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setRenderQuotedDelay(0.2)
        var draft: ComposeDraft = ComposeDraft(accountID: 1)
        draft.quoted = quoted(showing: [])
        let compose: ComposeModel = ComposeModel(
            draft: draft, accounts: try service.accounts(), initialFocus: .to, service: service, previewDebounce: .zero)
        let rendering: Task<Void, Never> = Task { await compose.renderQuoted() }
        try await Task.sleep(for: .milliseconds(50))
        compose.removeQuotedOriginal()
        await rendering.value
        XCTAssertNil(compose.quotedRendering)
    }

    // MARK: Outbox pane

    /// The pane draws the user's text on the pane and the original under
    /// it: in a dark colour set a light-only original is darkened, or on
    /// paper with darkening off.
    func testOutgoingBodyParts() {
        let dark: ColorSet = BuiltInThemes.arctic.dark
        let light: ColorSet = BuiltInThemes.arctic.light
        let plain: OutgoingMessage = OutgoingMessage(document: "<p>Hi</p>", to: [], cc: [], bcc: [], attachments: [])
        XCTAssertEqual(OutgoingBody(message: plain, activeSet: dark, darkening: true).note, "<p>Hi</p>")
        XCTAssertNil(OutgoingBody(message: plain, activeSet: dark, darkening: true).quoted)
        XCTAssertEqual(OutgoingBody(message: plain, activeSet: dark, darkening: false).quotedTreatment, .asIs)

        let forward: OutgoingMessage = OutgoingMessage(
            document: "<p>Hi Mira</p>", to: [], cc: [], bcc: [], attachments: [], quotedDocument: "<p>Offer</p>",
            quotedNeedsLightPaper: true)
        let onDark: OutgoingBody = OutgoingBody(message: forward, activeSet: dark, darkening: false)
        XCTAssertEqual(onDark.note, "<p>Hi Mira</p>")
        XCTAssertEqual(onDark.quoted, "<p>Offer</p>")
        XCTAssertEqual(onDark.caption, "Forwarded message", "sender and date not known")
        var named: OutgoingMessage = forward
        named.quotedSender = "Northside Roasters"
        named.quotedDate = 1_796_023_800
        XCTAssertEqual(
            OutgoingBody(message: named, activeSet: dark, darkening: true).caption,
            "Forwarded message · Northside Roasters · \(MessageFormatting.dayAndTime(1_796_023_800))")
        XCTAssertTrue(onDark.quotedOnPaper)
        XCTAssertEqual(onDark.quotedTreatment, .paper)
        let darkened: OutgoingBody = OutgoingBody(message: forward, activeSet: dark, darkening: true)
        XCTAssertEqual(darkened.quotedTreatment, .darkened)
        XCTAssertFalse(darkened.quotedOnPaper, "a darkened original sits on the pane")
        XCTAssertEqual(
            OutgoingBody(message: forward, activeSet: light, darkening: false).quotedTreatment, .asIs,
            "the light appearance never uses the card")
        XCTAssertEqual(OutgoingBody(message: forward, activeSet: light, darkening: true).quotedTreatment, .asIs)

        var supported: OutgoingMessage = forward
        supported.quotedNeedsLightPaper = false
        XCTAssertEqual(
            OutgoingBody(message: supported, activeSet: dark, darkening: false).quotedTreatment, .asIs, "an original with dark support")
        XCTAssertEqual(OutgoingBody(message: supported, activeSet: dark, darkening: true).quotedTreatment, .asIs)

        var bare: OutgoingMessage = forward
        bare.document = "<html><head><style>p { margin: 0 }</style></head><body>\n <p>&nbsp;</p><br>\n</body></html>"
        XCTAssertNil(OutgoingBody(message: bare, activeSet: dark, darkening: true).note, "an empty text leaves no gap")
        XCTAssertEqual(OutgoingBody(message: bare, activeSet: dark, darkening: true).quoted, "<p>Offer</p>")

        var empty: OutgoingMessage = plain
        empty.document = "<html><body></body></html>"
        XCTAssertEqual(
            OutgoingBody(message: empty, activeSet: dark, darkening: true).note, "<html><body></body></html>",
            "without a quoted original the document is drawn as before")
    }

    /// What counts as an empty document.
    func testEmptyDocument() {
        XCTAssertTrue(OutgoingBody.isEmpty(document: ""))
        XCTAssertTrue(OutgoingBody.isEmpty(document: "<html><head><title>x</title></head><body> <p></p> </body></html>"))
        XCTAssertTrue(OutgoingBody.isEmpty(document: "<style>a{}</style><!-- note --><div>&nbsp;\n</div>"))
        XCTAssertFalse(OutgoingBody.isEmpty(document: "<html><body><p>Hi</p></body></html>"))
        XCTAssertFalse(OutgoingBody.isEmpty(document: #"<body><img src="rimu-cid:a"></body>"#), "an image is content")
        XCTAssertFalse(OutgoingBody.isEmpty(document: "<body><hr></body>"))
    }

    /// The Outbox reads a queued forward with its original apart from the text.
    func testOutboxReadsTheQuotedDocument() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setQuotedNeedsLightPaper(true)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("FYI")
        quick.compose.typeAddress("anna@example.org,", in: .to)
        await model.sendQuickReply()
        await model.outbox.refresh()
        let entry: OutboxEntry = try XCTUnwrap(model.outbox.entries.first)

        let read: OutgoingMessage? = await model.outgoingMessage(entry.id)
        let message: OutgoingMessage = try XCTUnwrap(read)
        XCTAssertEqual(message.quotedDocument, "<html><body><div>Forwarded message</div><p>Body 1</p></body></html>")
        XCTAssertTrue(message.quotedNeedsLightPaper)
        let parts: OutgoingBody = OutgoingBody(message: message, activeSet: BuiltInThemes.arctic.dark, darkening: true)
        XCTAssertEqual(parts.note, message.document)
        XCTAssertTrue(parts.caption.hasPrefix("Forwarded message · "), parts.caption)
        XCTAssertEqual(parts.quotedTreatment, .darkened)
        XCTAssertTrue(
            OutgoingBody(message: message, activeSet: BuiltInThemes.arctic.dark, darkening: false).quotedOnPaper)
    }
}
