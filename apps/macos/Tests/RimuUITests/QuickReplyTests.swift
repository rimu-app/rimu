import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The quick-reply box under a conversation: opening it, the context row,
/// modes, recipients, From, the signature note, sending, undo, the full
/// editor and drafts, over the fake service (which never sends anything).
@MainActor
final class QuickReplyTests: XCTestCase {
    /// A fake with two accounts (the first with a signature) and one read
    /// conversation of messages 1...3 (1 is the newest) in the first account's inbox.
    ///
    /// - Parameter signature: The first account's signature.
    /// - Returns: The fake.
    private func makeService(signature: String = "Gleb") -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: signature)
        service.addAccount(id: 2, email: "work@example.com", signature: "Gleb, Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        return service
    }

    /// A model over the fake with the conversation open (message 1, the newest, expanded).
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

    /// The open quick reply.
    ///
    /// - Parameter model: The app model.
    /// - Returns: It, failing the test when none is open.
    private func openBox(_ model: AppModel) throws -> QuickReplyModel {
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.isOpen)
        return quick
    }

    // MARK: Opening

    /// `r` opens the box in place (no window) on the newest message, its
    /// draft exactly the compose reply, the box showing none of the tail.
    func testReplyKeyOpensTheBoxOnTheNewestMessage() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)

        await model.perform(.reply)

        let quick: QuickReplyModel = try openBox(model)
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertEqual(quick.mode, .reply)
        XCTAssertEqual(quick.targetID, 1)
        XCTAssertFalse(quick.isEarlier, "no context row on the newest message")
        XCTAssertEqual(quick.userText, "")
        XCTAssertEqual(quick.compose.draft.markdown, "\n\n-- \nGleb\n\n> quoted 1", "as compose would start it")
        XCTAssertEqual(quick.compose.draft.to, "sender1@example.com, ", "finished, so it shows as a chip")
    }

    /// `a` and `f` open in their modes; a click on the idle field is `r`.
    func testReplyAllAndForwardKeysOpenTheirModes() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.replyAll)
        XCTAssertEqual(try openBox(model).mode, .replyAll)
        XCTAssertEqual(model.reader.quickReply?.compose.chips(in: .cc).map(\.label), ["carl@example.com"])

        await model.perform(.forward)
        let quick: QuickReplyModel = try openBox(model)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertEqual(quick.compose.draft.to, "", "To starts empty")
        XCTAssertEqual(quick.compose.draft.subject, "Fwd: Subject 1")
        XCTAssertEqual(quick.compose.initialFocus, .body, "the same draft keeps its model")
    }

    /// A message's own reply button answers that message, with the context row.
    func testMessageReplyButtonAnswersThatMessage() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try openBox(model)
        XCTAssertEqual(quick.targetID, 3)
        XCTAssertTrue(quick.isEarlier)
        XCTAssertEqual(quick.compose.draft.inReplyTo, 3)
        XCTAssertEqual(QuickReplyLayout.context(sender: "Mira Chen", date: "Nov 26"), "Replying to Mira Chen · Nov 26")
    }

    /// After `n`/`p`, `r` answers the focused message; "Reply to the latest
    /// instead" moves it to the newest, with the newest's recipients.
    func testFocusedMessageAndReplyToLatest() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.previousInThread)
        XCTAssertEqual(model.reader.focusedID, 2)

        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        XCTAssertEqual(quick.targetID, 2)
        XCTAssertTrue(quick.isEarlier)
        quick.setUserText("Agreed.")
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.label), ["sender2@example.com"])

        await model.replyToLatestInstead()
        XCTAssertEqual(quick.targetID, 1)
        XCTAssertFalse(quick.isEarlier)
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.label), ["sender1@example.com"], "recipients reset")
        XCTAssertEqual(quick.compose.draft.inReplyTo, 1)
        XCTAssertEqual(quick.compose.draft.markdown, "Agreed.\n\n-- \nGleb\n\n> quoted 1", "the text stays, the quote follows")
    }

    // MARK: Modes, recipients, From

    /// The mode menu recomputes recipients and subject and keeps the text.
    func testModeMenuRecomputesRecipients() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        quick.setUserText("Hi")

        await model.setQuickReplyMode(.replyAll)
        XCTAssertEqual(quick.mode, .replyAll)
        XCTAssertEqual(quick.compose.chips(in: .cc).map(\.label), ["carl@example.com"])

        await model.setQuickReplyMode(.forward)
        XCTAssertEqual(quick.compose.draft.to, "")
        XCTAssertEqual(quick.compose.draft.cc, "")
        XCTAssertEqual(quick.compose.draft.subject, "Fwd: Subject 1")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nGleb", "a forward's tail is the signature only")
        XCTAssertEqual(quick.compose.draft.quoted?.html, "<div>Forwarded message</div><p>Body 1</p>")

        await model.setQuickReplyMode(.reply)
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.label), ["sender1@example.com"])
        XCTAssertEqual(quick.userText, "Hi")
        XCTAssertNil(quick.compose.draft.quoted, "a reply quotes in its Markdown")
    }

    /// Recipients are chips: typing an address and a comma adds one, the x removes it.
    func testChipsAddAndRemove() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let compose: ComposeModel = try openBox(model).compose
        compose.setTyping("anna@example.org,", in: .to)
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["sender1@example.com", "anna@example.org"])
        compose.removeChip(at: 0, in: .to)
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["anna@example.org"])
    }

    /// Choosing another account's address swaps the signature in the tail,
    /// and the checkbox follows whether the account has a signature.
    func testFromMenuSwapsTheSignatureAndTheCheckbox() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        quick.setUserText("Hi")
        XCTAssertTrue(quick.showsSignatureCheckbox)

        quick.chooseFrom(accountID: 2, email: "work@example.com")
        XCTAssertEqual(quick.compose.draft.accountID, 2)
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nGleb, Work\n\n> quoted 1")
    }

    /// Without a signature the checkbox is hidden and nothing is added.
    func testNoSignatureHidesTheCheckbox() async throws {
        let model: AppModel = await makeModel(makeService(signature: ""))
        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        XCTAssertFalse(quick.showsSignatureCheckbox)
        quick.setUserText("Hi")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n> quoted 1")
    }

    // MARK: Sending

    /// Send queues exactly what compose would (text, signature, quote), shows
    /// the undo bar and returns the box to idle; undo brings the box back.
    func testSendMatchesComposeAndUndoReopensTheBox() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        quick.setUserText("Works for me.")

        XCTAssertTrue(model.handleQuickReplyKey(.compose(.send)))
        try await waitUntil { !service.sentDrafts.isEmpty }

        let reply: DraftInfo = try service.replyDraft(messageId: 1, replyAll: false)
        var expected: ComposeDraft = QuickReplyModel.committingRecipients(ComposeDraft.answering(reply, signature: DraftSignature(text: "Gleb", position: .afterText)))
        expected.markdown = "Works for me." + expected.markdown
        // A compose window makes the signature choice when it opens: the account signs replies.
        expected.addsSignature = true
        XCTAssertEqual(service.sentDrafts.last, expected.info(), "the same message compose would send")
        try await waitUntil { !quick.isOpen }
        XCTAssertFalse(quick.isEditing)
        XCTAssertEqual(model.undo.offer?.label, "Sending…")
        XCTAssertNil(quick.firstLine, "the idle row shows the placeholder again")

        await model.perform(.undo)
        XCTAssertTrue(quick.isOpen, "undo reopens the box")
        XCTAssertTrue(quick.isEditing)
        XCTAssertEqual(quick.userText, "Works for me.")
        XCTAssertTrue(model.compose.pendingOpen.isEmpty, "no compose window")
    }

    // MARK: Full editor, Esc and drafts

    /// `⌘O` moves the very draft to a compose window and closes the box.
    func testFullEditorCarriesEverything() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.replyAll)
        let quick: QuickReplyModel = try openBox(model)
        quick.setUserText("Hi")
        quick.chooseFrom(accountID: 2, email: "work@example.com")

        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))

        XCTAssertNil(model.reader.quickReply)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertTrue(compose === quick.compose)
        XCTAssertEqual(model.compose.pendingOpen, [compose.id])
        XCTAssertEqual(compose.chips(in: .cc).map(\.label), ["carl@example.com"])
        XCTAssertEqual(compose.draft.fromAddress, "work@example.com")
        XCTAssertEqual(compose.draft.markdown, "Hi\n\n-- \nGleb, Work\n\n> quoted 1")
    }

    /// A reply switched to reply all in the box has Cc recipients the
    /// compose model did not start with: the compose window shows its Cc row.
    func testFullEditorShowsCcGainedInTheBox() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        XCTAssertFalse(quick.compose.showsCc, "a reply to one person has no Cc row")
        await model.setQuickReplyMode(.replyAll)
        XCTAssertEqual(quick.compose.chips(in: .cc).map(\.label), ["carl@example.com"])

        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))

        XCTAssertTrue(quick.compose.showsCc)
        XCTAssertFalse(quick.compose.showsBcc, "no Bcc recipients, no Bcc row")
    }

    /// Recipients added to Cc or Bcc after the draft was opened show their
    /// rows, and a row stays once its last recipient is removed.
    func testCcAndBccRowsFollowTheirRecipients() async throws {
        let model: AppModel = await makeModel(makeService())
        await model.perform(.reply)
        let compose: ComposeModel = try openBox(model).compose

        compose.typeAddress("dora@example.com,", in: .cc)
        XCTAssertTrue(compose.showsCc)
        XCTAssertFalse(compose.showsBcc)
        compose.typeAddress("erin@example.com,", in: .bcc)
        XCTAssertTrue(compose.showsBcc)

        compose.removeChip(at: 0, in: .bcc)
        XCTAssertTrue(compose.chips(in: .bcc).isEmpty)
        XCTAssertTrue(compose.showsBcc, "the row does not vanish under the cursor")
    }

    /// Esc closes the box and saves the text as a draft of the conversation;
    /// the idle row shows its first line, and opening restores exactly the
    /// user's part (also after the conversation was opened again).
    func testEscapeSavesAndOpeningRestores() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try openBox(model)
        quick.setUserText("First line\nsecond")

        XCTAssertTrue(model.handleQuickReplyKey(.compose(.escape)))
        XCTAssertFalse(quick.isOpen)
        XCTAssertEqual(quick.firstLine, "First line")
        await quick.compose.saveNow()
        await model.refreshDrafts()
        XCTAssertEqual(model.savedQuickReplyLine(threadID: 100), "First line")

        model.reader.dropQuickReply()
        await model.open(1)
        XCTAssertNil(model.reader.quickReply)
        await model.perform(.reply)

        let restored: QuickReplyModel = try openBox(model)
        XCTAssertEqual(restored.userText, "First line\nsecond", "only the user's part")
        XCTAssertTrue(restored.hasTail)
        XCTAssertEqual(restored.compose.draft.markdown, "First line\nsecond\n\n-- \nGleb\n\n> quoted 1")
        XCTAssertNotNil(restored.compose.savedDraftID, "keeps saving to the same draft")
    }

    // MARK: Pure parts

    /// The split between the box's text and the tail round-trips; an edited tail falls back to everything.
    func testTextSplit() {
        let tail: String = QuickReplyText.tail(original: "\n\n> quoted", signature: DraftSignature(text: "Gleb", position: .afterText))
        XCTAssertEqual(tail, "\n\n-- \nGleb\n\n> quoted")
        let full: String = QuickReplyText.join(user: "Hi", tail: tail)
        XCTAssertEqual(QuickReplyText.userPart(of: full, tail: tail), "Hi")
        XCTAssertNil(QuickReplyText.userPart(of: "Hi\n\n> edited", tail: tail))
        XCTAssertEqual(QuickReplyText.userPart(of: "Hi", tail: ""), "Hi")
        XCTAssertEqual(QuickReplyText.firstLine(of: "\n  Hello \nmore"), "Hello")
        XCTAssertNil(QuickReplyText.firstLine(of: " \n"))
    }

    /// The body grows from 84 to half the pane.
    func testBodyHeight() {
        XCTAssertEqual(QuickReplyLayout.bodyHeight(textHeight: 22, paneHeight: 800), 84)
        XCTAssertEqual(QuickReplyLayout.bodyHeight(textHeight: 200, paneHeight: 800), 224)
        XCTAssertEqual(QuickReplyLayout.bodyHeight(textHeight: 900, paneHeight: 800), 400)
        XCTAssertEqual(QuickReplyLayout.bodyHeight(textHeight: 900, paneHeight: 0), 924)
    }

    /// Every mode has its label.
    func testModeLabels() {
        XCTAssertEqual(QuickReplyMode.allCases.map(\.label), ["Reply", "Reply all", "Forward"])
        for mode: QuickReplyMode in QuickReplyMode.allCases {
            _ = QuickReplyRecipientsRow.icon(for: mode)
            _ = AppModel.composeFocus(for: mode)
        }
    }

    /// The box's keys: ⌘O, ⌘Return, Esc and the suggestion keys; not Zen or the preview.
    func testKeys() {
        XCTAssertEqual(QuickReplyKey.from(keyCode: 31, characters: "o", modifiers: [.command]), .fullEditor)
        XCTAssertEqual(QuickReplyKey.from(keyCode: 36, characters: "\r", modifiers: [.command]), .compose(.send))
        XCTAssertEqual(QuickReplyKey.from(keyCode: 53, characters: "\u{1B}", modifiers: []), .compose(.escape))
        XCTAssertNil(QuickReplyKey.from(keyCode: 47, characters: ".", modifiers: [.command]))
        XCTAssertNil(QuickReplyKey.from(keyCode: 35, characters: "p", modifiers: [.command]))
        XCTAssertNil(QuickReplyKey.from(keyCode: 0, characters: "a", modifiers: []))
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
