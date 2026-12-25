import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Compose, reply, send with undo, preview, address validation and signatures,
/// over the fake service (which never sends anything).
@MainActor
final class ComposeTests: XCTestCase {
    /// The inbox used by the fixtures.
    private let inbox: Int64 = 10

    /// A fake with one account (with a signature) and an inbox holding messages 1...3.
    ///
    /// - Parameter signature: The account's signature.
    /// - Returns: The fake.
    private func makeService(signature: String = "Gleb") -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: signature)
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: inbox)
        return service
    }

    /// A model over the fake, with a long undo window and no debounces.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model with its initial state loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// The single open compose model.
    ///
    /// - Parameter model: The app model.
    /// - Returns: The compose model, failing the test when there is not exactly one.
    private func onlyDraft(_ model: AppModel) throws -> ComposeModel {
        XCTAssertEqual(model.compose.models.count, 1)
        return try XCTUnwrap(model.compose.models.values.first)
    }

    /// The open quick reply's draft under the shown conversation.
    ///
    /// - Parameter model: The app model.
    /// - Returns: Its compose model, failing the test when no quick reply is open.
    private func quickDraft(_ model: AppModel) throws -> ComposeModel {
        XCTAssertTrue(model.compose.models.isEmpty, "a quick reply opens no window")
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.isOpen)
        return quick.compose
    }

    // MARK: Addresses and signatures

    /// Bare and named addresses parse; malformed entries are reported.
    func testAddressParsing() {
        let parsed: AddressList.Parsed = AddressList.parse("anna@example.com, Bob B <bob@ex.org>; carl@x.io\n")
        XCTAssertEqual(parsed.addresses, ["anna@example.com", "bob@ex.org", "carl@x.io"])
        XCTAssertEqual(parsed.invalid, [])

        let bad: AddressList.Parsed = AddressList.parse("anna, bob@, @x.org, a b@c.de, x@y, Dan <dan@d.com")
        XCTAssertEqual(bad.addresses, [])
        XCTAssertEqual(bad.invalid, ["anna", "bob@", "@x.org", "a b@c.de", "x@y", "Dan <dan@d.com"])

        XCTAssertEqual(AddressList.parse("  ,  ,").addresses, [])
        XCTAssertEqual(AddressList.parse("anna", includeTrailing: false).invalid, [], "the entry being typed is not judged")
        XCTAssertEqual(AddressList.parse("anna, ", includeTrailing: false).invalid, ["anna"])
    }

    /// New messages start with the signature after a blank line and `-- `.
    func testSignatureInsertion() async throws {
        XCTAssertEqual(ComposeDraft.signatureBlock("Gleb\n"), "\n\n-- \nGleb")
        XCTAssertEqual(ComposeDraft.signatureBlock("  "), "")

        let model: AppModel = await makeModel(makeService(signature: "Gleb"))
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        XCTAssertEqual(draft.draft.markdown, "\n\n-- \nGleb")
        XCTAssertEqual(draft.initialFocus, .to)
        XCTAssertTrue(draft.isUntouched)
        XCTAssertEqual(model.compose.takePendingOpen(), [draft.id], "the view is asked to open its window")
    }

    /// Without a signature a new message is empty.
    func testNoSignature() async throws {
        let model: AppModel = await makeModel(makeService(signature: ""))
        await model.perform(.compose)
        XCTAssertEqual(try onlyDraft(model).draft.markdown, "")
    }

    /// Switching account swaps an untouched signature.
    func testAccountSwitchSwapsSignature() {
        let service: FakeMailService = makeService(signature: "One")
        service.addAccount(id: 2, email: "two@example.com", signature: "Two")
        let accounts: [AccountInfo] = try! service.accounts()
        let compose: ComposeModel = ComposeModel(
            draft: ComposeDraft.new(from: accounts[0]),
            accounts: accounts,
            initialFocus: .to,
            service: service
        )
        compose.setMarkdown("Hello" + ComposeDraft.signatureBlock("One"))
        compose.setAccount(2)
        XCTAssertEqual(compose.draft.markdown, "Hello\n\n-- \nTwo")
        XCTAssertEqual(compose.draft.accountID, 2)
    }

    // MARK: Reply

    /// `r` and `a` open prefilled reply drafts in the quick-reply box, with
    /// the cursor above the quote.
    func testReplyAndReplyAllOpenPrefilled() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(2)

        await model.perform(.reply)
        let reply: ComposeModel = try quickDraft(model)
        XCTAssertEqual(reply.chips(in: .to).map(\.label), ["sender2@example.com"])
        XCTAssertEqual(reply.draft.cc, "")
        XCTAssertEqual(reply.draft.subject, "Re: Subject 2")
        XCTAssertEqual(reply.draft.inReplyTo, 2)
        XCTAssertTrue(
            reply.draft.markdown.hasPrefix("\n\n-- \nGleb\n\n> quoted 2"), "the signature sits above the quote: \(reply.draft.markdown)")
        XCTAssertEqual(reply.initialFocus, .body)

        await model.perform(.replyAll)
        let all: ComposeModel = try quickDraft(model)
        XCTAssertEqual(all.chips(in: .cc).map(\.label), ["carl@example.com"])
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A reply and a forward carry the account's signature above the original.
    func testReplyAndForwardCarryTheSignatureAboveTheOriginal() {
        let block: String = ComposeDraft.signatureBlock("Gleb\nRimu")
        XCTAssertEqual(
            ComposeDraft.withSignature(block, above: "\n\n> quoted"), "\n\n-- \nGleb\nRimu\n\n> quoted",
            "typing space, signature, then the quote")
        XCTAssertEqual(ComposeDraft.withSignature("", above: "\n\n> quoted"), "\n\n> quoted", "no signature, no change")
        XCTAssertEqual(ComposeDraft.withSignature(block, above: "\n\n"), block, "nothing quoted")

        let info: DraftInfo = DraftInfo(
            accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Fwd: Plan",
            markdown: "\n\n", inReplyTo: nil, attachments: [],
            quoted: QuotedOriginal(html: "<p>See the notes.</p>", text: "See the notes."))
        let draft: ComposeDraft = ComposeDraft.answering(info, signature: DraftSignature(text: " Gleb ", position: .afterText))
        XCTAssertEqual(draft.markdown, "\n\n-- \nGleb", "a forward's Markdown is the typing space and the signature")
        XCTAssertEqual(draft.quoted, info.quoted, "the original travels apart from the Markdown")
        XCTAssertEqual(ComposeDraft.answering(info, signature: DraftSignature(text: "", position: .afterText)).markdown, "\n\n")
        XCTAssertEqual(draft.subject, "Fwd: Plan")
    }

    /// Forward opens the core's forward draft in the quick-reply box: no
    /// recipients, the "Fwd:" subject, the original as the quoted pair, the
    /// original's attachments, the cursor in To.
    func testForwardOpensTheForwardDraft() async throws {
        let service: FakeMailService = makeService()
        service.setAttachments([AttachmentFile(filename: "notes.txt", mime: "text/plain", data: Data("hi".utf8))], for: 1)
        let model: AppModel = await makeModel(service)
        await model.open(1)
        XCTAssertTrue(model.canPerform(.forward))

        await model.perform(.forward)

        let forward: ComposeModel = try quickDraft(model)
        XCTAssertEqual(forward.draft.to, "")
        XCTAssertEqual(forward.draft.subject, "Fwd: Subject 1")
        XCTAssertFalse(forward.draft.markdown.contains("Forwarded message"), "the original is not flattened into the Markdown")
        XCTAssertEqual(
            forward.draft.quoted,
            QuotedOriginal(
                html: "<div>Forwarded message</div><p>Body 1</p>", text: "---------- Forwarded message ----------\nBody 1"))
        XCTAssertEqual(forward.draft.attachments.map(\.filename), ["notes.txt"])
        XCTAssertEqual(forward.initialFocus, .to)
        XCTAssertNil(model.notice)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    // MARK: Send and undo

    /// Send queues the message, closes the window (phase `.sent`), offers
    /// undo; undo makes it a saved draft and reopens the intact draft.
    func testSendOffersUndoAndUndoRestoresTheDraft() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        _ = model.compose.takePendingOpen()
        draft.setAddresses(.to, "anna@example.com, Bob <bob@example.com>")
        draft.setSubject("Hello")
        draft.setMarkdown("Hi there" + draft.draft.markdown)

        let outboxID: Int64? = await draft.send()

        XCTAssertEqual(outboxID, 100)
        XCTAssertEqual(draft.phase, .sent(outboxID: 100))
        XCTAssertEqual(service.sentDrafts.first?.to, ["anna@example.com", "bob@example.com"])
        XCTAssertEqual(service.sentDrafts.first?.subject, "Hello")
        XCTAssertEqual(model.undo.offer?.kind, .send(outboxID: 100))
        XCTAssertEqual(model.undo.offer?.label, "Sending…")

        await model.perform(.undo)

        XCTAssertEqual(draft.phase, .editing)
        XCTAssertEqual(draft.draft.subject, "Hello")
        XCTAssertEqual(draft.draft.markdown, "Hi there\n\n-- \nGleb")
        XCTAssertEqual(model.compose.takePendingOpen(), [draft.id], "the window opens again")
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(service.mainThreadCalls, 0)
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
        XCTAssertEqual(try service.drafts().map(\.subject), ["Hello"])
    }

    /// The Outbox counts a queued message after a send.
    func testOutboxCountAfterSend() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        draft.setAddresses(.to, "anna@example.com")
        await draft.send()
        await model.outbox.refresh()
        XCTAssertEqual(model.outbox.waitingCount, 1)
        XCTAssertTrue(model.showsOutboxRow)
    }

    /// A failed send keeps the window open with the error.
    func testSendFailureKeepsTheWindowOpen() async throws {
        let service: FakeMailService = makeService()
        service.failSend(with: RimuError.Invalid(message: "no SMTP server"))
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        draft.setAddresses(.to, "anna@example.com")

        let outboxID: Int64? = await draft.send()

        XCTAssertNil(outboxID)
        XCTAssertEqual(draft.phase, .editing)
        XCTAssertEqual(draft.sendError, "Could not send: no SMTP server")
        XCTAssertNil(model.undo.offer)
        XCTAssertTrue(draft.shouldSave, "the changed draft is kept as a draft when the window closes")
    }

    /// Malformed addresses or no recipients block sending with a visible error.
    func testValidationBlocksSending() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)

        await draft.send()
        XCTAssertEqual(draft.sendError, "Add at least one recipient.")

        draft.setAddresses(.cc, "anna@example.com, nope")
        XCTAssertEqual(draft.invalidEntries(in: .cc), ["nope"], "after a send attempt the last entry is judged too")
        await draft.send()
        XCTAssertEqual(draft.sendError, "Cc: not an address: nope")
        XCTAssertTrue(service.sentDrafts.isEmpty)
    }

    /// Discarding deletes the saved draft; the closed window's draft stays
    /// registered for the "Draft discarded" undo.
    func testDiscardDeletesTheDraft() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        draft.setSubject("x")
        await draft.saveNow()
        XCTAssertEqual(service.savedDraftCount, 1)

        await draft.discard()
        XCTAssertEqual(service.savedDraftCount, 0)
        await draft.windowDidClose()
        XCTAssertEqual(service.savedDraftCount, 0, "a discarded draft is not saved on close")

        model.compose.windowClosed(draft.id)
        XCTAssertNotNil(model.compose.model(for: draft.id), "kept for the undo")
        XCTAssertEqual(model.undo.offer?.label, "Draft discarded")
    }

    // MARK: Preview

    /// The preview renders once after a burst of edits, off the main thread.
    func testPreviewIsDebouncedAndOffMain() async throws {
        let service: FakeMailService = makeService()
        let account: AccountInfo = try XCTUnwrap(try service.accounts().first)
        let mainThreadCallsBefore: Int = service.mainThreadCalls  // the test's own setup call above
        let compose: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: account.id),
            accounts: [account],
            initialFocus: .to,
            service: service,
            previewDebounce: .milliseconds(150)
        )
        compose.setMarkdown("a")
        XCTAssertTrue(service.previewedMarkdown.isEmpty, "no preview while it is hidden")

        compose.togglePreview()
        await compose.previewTask?.value
        XCTAssertEqual(service.previewedMarkdown, ["a"])

        compose.setMarkdown("ab")
        compose.setMarkdown("abc")
        compose.setMarkdown("abcd")
        await compose.previewTask?.value

        XCTAssertEqual(service.previewedMarkdown, ["a", "abcd"], "one render after the burst")
        XCTAssertEqual(compose.previewDocument, "<p>abcd</p>")
        XCTAssertEqual(service.mainThreadCalls, mainThreadCallsBefore, "previews render off the main thread")
    }

    /// The preview always shows the current text: on showing it, after an
    /// edit made while it was hidden, and after Zen is switched.
    func testPreviewShowsTheCurrentText() async throws {
        let service: FakeMailService = makeService()
        let account: AccountInfo = try XCTUnwrap(try service.accounts().first)
        let compose: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: account.id, markdown: "start"), accounts: [account], initialFocus: .to,
            service: service, previewDebounce: .milliseconds(150))
        compose.togglePreview()
        await compose.previewTask?.value
        XCTAssertEqual(compose.previewDocument, "<p>start</p>", "rendered on toggle, with the opened text")
        compose.togglePreview()
        compose.setMarkdown("hidden edit")
        compose.togglePreview()
        await compose.previewTask?.value
        XCTAssertEqual(compose.previewDocument, "<p>hidden edit</p>")
        compose.setMarkdown("in zen")
        compose.toggleZen()
        await compose.previewTask?.value
        XCTAssertEqual(compose.previewDocument, "<p>in zen</p>", "switching Zen renders at once")
        compose.setMarkdown("last")
        await compose.previewTask?.value
        XCTAssertEqual(compose.previewDocument, "<p>last</p>", "the last edit always renders")
    }

    // MARK: Keys

    /// `c`, `r` and `a` map to commands and are ignored while typing; Esc is not.
    func testComposeKeysAndTyping() {
        XCTAssertEqual(KeyCommandMonitor.command(characters: "c", modifiers: [], isTyping: false), .compose)
        XCTAssertEqual(KeyCommandMonitor.command(characters: "r", modifiers: [], isTyping: false), .reply)
        XCTAssertEqual(KeyCommandMonitor.command(characters: "a", modifiers: [], isTyping: false), .replyAll)
        XCTAssertEqual(KeyCommandMonitor.command(characters: "f", modifiers: [], isTyping: false), .forward)
        for key in ["c", "r", "a", "j", "e"] {
            XCTAssertNil(KeyCommandMonitor.command(characters: key, modifiers: [], isTyping: true), key)
        }
        XCTAssertEqual(KeyCommandMonitor.command(characters: "\u{1B}", modifiers: [], isTyping: true), .clearSearch)
        XCTAssertNil(KeyCommandMonitor.command(characters: "r", modifiers: [.command], isTyping: false))
    }

    // MARK: Details

    /// Opening a message loads its header details with the body.
    func testDetailsLoadWithTheBody() async {
        let service: FakeMailService = makeService()
        service.setDetails(
            MessageDetailsInfo(
                from: [Person(name: "Anna", email: "anna@example.com")],
                to: [Person(name: "Me", email: "me@example.com"), Person(name: nil, email: "bob@example.com")],
                cc: [Person(name: "Carl", email: "carl@example.com")],
                subject: "Subject 2",
                attachments: [AttachmentInfo(filename: "invoice.pdf", mime: "application/pdf", size: 188_416)],
                mailboxId: inbox
            ),
            for: 2
        )
        let model: AppModel = await makeModel(service)

        await model.open(2)

        XCTAssertEqual(model.reader.details?.to.map(\.email), ["me@example.com", "bob@example.com"])
        XCTAssertEqual(model.reader.details?.cc.first?.name, "Carl")
        XCTAssertEqual(model.reader.details?.attachments.first?.filename, "invoice.pdf")
        XCTAssertEqual(
            AttachmentFormatting.meta(mime: "application/pdf", filename: "invoice.pdf", size: 188_416),
            "PDF · \(AttachmentFormatting.size(188_416))"
        )

        await model.open(3)
        XCTAssertEqual(model.reader.details?.subject, "Subject 3", "details follow the open message")
    }

    /// A new message whose first save fails is nowhere but in its window:
    /// closing that opens it again, and once saving works it closes.
    func testClosingANewMessageThatCannotBeSavedOpensItAgain() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        _ = model.compose.takePendingOpen()
        draft.setMarkdown("Words")
        service.failSave(with: RimuError.Storage(message: "disk full"))

        await model.compose.closeWindow(draft)

        XCTAssertEqual(model.compose.takePendingOpen(), [draft.id])
        XCTAssertTrue(try onlyDraft(model) === draft)
        XCTAssertNotNil(draft.saveError)
        XCTAssertEqual(draft.draft.markdown, "Words")

        service.failSave(with: nil)
        await model.compose.closeWindow(draft)
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertEqual(try service.drafts().count, 1)
    }
}
