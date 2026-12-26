import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A message's own "Add signature" choice: what it starts with, how ticking
/// and unticking changes the text, what is sent, and when it starts over.
@MainActor
final class SignatureChoiceTests: XCTestCase {
    /// Every kind signed, right after the text: what an account starts with.
    private static let standard: SignatureChoices = SignatureChoices(
        onNew: true, onReplies: true, onForwards: true, position: .afterText)

    /// Choices that differ from the standard ones.
    ///
    /// - Parameter change: Edits the standard choices.
    /// - Returns: The choices.
    private func choices(_ change: (inout SignatureEdit) -> Void) -> SignatureChoices {
        var edit: SignatureEdit = SignatureEdit()
        change(&edit)
        return edit.applied(to: Self.standard)
    }

    /// A fake with account 1 ("Gleb", the given choices) and account 2 ("Two", signing everything).
    ///
    /// - Parameters:
    ///   - choices: The first account's signature choices.
    ///   - signature: The first account's signature.
    /// - Returns: The fake.
    private func service(_ choices: SignatureChoices, signature: String = "Gleb") -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: signature, signatureOptions: choices)
        service.addAccount(id: 2, email: "two@example.com", signature: "Two")
        return service
    }

    /// A draft of a kind as the app starts it for the first account.
    ///
    /// - Parameters:
    ///   - kind: The kind of mail.
    ///   - account: The sending account.
    /// - Returns: The draft: new mail, a reply quoting one line, or a forward carrying an original.
    private func draft(_ kind: DraftKind, from account: AccountInfo) -> ComposeDraft {
        switch kind {
        case .new:
            return ComposeDraft.new(from: account)
        case .reply:
            let info: DraftInfo = DraftInfo(
                accountId: account.id, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Re: Plan",
                markdown: "\n\nAnna wrote:\n\n> quoted\n", inReplyTo: 5, attachments: [])
            return ComposeDraft.answering(info, signature: account.draftSignature(for: .reply))
        case .forward:
            let info: DraftInfo = DraftInfo(
                accountId: account.id, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Fwd: Plan",
                markdown: "\n\n", inReplyTo: nil, forwardOf: 5, attachments: [],
                quoted: QuotedOriginal(html: "<p>See the notes.</p>", text: "See the notes."))
            return ComposeDraft.answering(info, signature: account.draftSignature(for: .forward))
        }
    }

    /// A compose window's model for a kind of mail from the first account.
    ///
    /// - Parameters:
    ///   - kind: The kind of mail.
    ///   - choices: The first account's signature choices.
    ///   - signature: The first account's signature.
    /// - Returns: The model and the fake behind it.
    private func compose(
        _ kind: DraftKind, _ choices: SignatureChoices, signature: String = "Gleb"
    ) throws -> (ComposeModel, FakeMailService) {
        let service: FakeMailService = service(choices, signature: signature)
        let accounts: [AccountInfo] = try service.accounts()
        let model: ComposeModel = ComposeModel(
            draft: draft(kind, from: accounts[0]), accounts: accounts, initialFocus: .body, service: service,
            autosaveDelay: .seconds(3600))
        return (model, service)
    }

    /// A model with one conversation open, its account with the given choices.
    ///
    /// - Parameter choices: The account's signature choices.
    /// - Returns: The model and the fake.
    private func openConversation(_ choices: SignatureChoices) async -> (AppModel, FakeMailService) {
        let service: FakeMailService = service(choices)
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        return (await QuickReplyFixtures.makeModel(service), service)
    }

    // MARK: What it starts with

    /// The checkbox starts with the account's switch for the kind of mail,
    /// and shows whenever the account has a signature.
    func testStartsWithTheAccountsSwitchForEveryKind() throws {
        for kind: DraftKind in DraftKind.allCases {
            for off: DraftKind? in [nil] + DraftKind.allCases.map(Optional.some) {
                let (model, _) = try compose(kind, choices { if let off { $0.set(false, for: off) } })
                XCTAssertEqual(model.addsSignature, kind != off, "\(kind), \(String(describing: off)) off")
                XCTAssertEqual(model.draft.addsSignature, kind != off, "the choice is made when the window opens")
                XCTAssertTrue(model.showsSignatureCheckbox, "it can add the signature once")
                XCTAssertTrue(model.isUntouched)
            }
            let (unsigned, _) = try compose(kind, Self.standard, signature: " \n")
            XCTAssertFalse(unsigned.showsSignatureCheckbox, "no signature, no checkbox")
            XCTAssertFalse(unsigned.addsSignature)
        }
    }

    /// A draft that carries its choice keeps it, whatever the account says.
    func testASavedChoiceWins() throws {
        let service: FakeMailService = service(Self.standard)
        let accounts: [AccountInfo] = try service.accounts()
        var saved: ComposeDraft = ComposeDraft(accountID: 1, markdown: "Hello")
        saved.addsSignature = false
        let model: ComposeModel = ComposeModel(draft: saved, accounts: accounts, initialFocus: .body, service: service)
        XCTAssertFalse(model.addsSignature)
        XCTAssertEqual(model.info().addsSignature, false)
        XCTAssertEqual(ComposeDraft(info: model.info()).addsSignature, false, "it comes back from the core's record")
    }

    // MARK: Ticking and unticking in a compose window

    /// New mail: the block leaves the end of the text and comes back.
    func testNewMailLosesAndGetsTheBlock() throws {
        let (model, _) = try compose(.new, Self.standard)
        XCTAssertEqual(model.draft.markdown, "\n\n-- \nGleb")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "")
        XCTAssertFalse(model.addsSignature)
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "\n\n-- \nGleb")
        XCTAssertTrue(model.isUntouched, "off and on again is where it started")

        model.setMarkdown("Hello\n\n-- \nGleb")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "Hello")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Hello\n\n-- \nGleb")
    }

    /// An account that does not sign new mail: ticking adds the signature once.
    func testTickingAddsTheSignatureOnce() throws {
        let (model, _) = try compose(.new, choices { $0.onNew = false })
        XCTAssertEqual(model.draft.markdown, "")
        model.setMarkdown("Hello")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Hello\n\n-- \nGleb")
        XCTAssertEqual(model.info().addsSignature, true)
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Hello\n\n-- \nGleb", "ticked already: nothing changes")
    }

    /// A reply signed after the text: the block leaves its place above the
    /// quote and comes back there, also once something was typed.
    func testReplySignedAfterTheText() throws {
        let (model, _) = try compose(.reply, Self.standard)
        XCTAssertEqual(model.draft.markdown, "\n\n-- \nGleb\n\nAnna wrote:\n\n> quoted\n")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "\n\nAnna wrote:\n\n> quoted\n")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "\n\n-- \nGleb\n\nAnna wrote:\n\n> quoted\n")

        model.setMarkdown("Hi Anna\n\n-- \nGleb\n\nAnna wrote:\n\n> quoted\n")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "Hi Anna\n\nAnna wrote:\n\n> quoted\n")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Hi Anna\n\n-- \nGleb\n\nAnna wrote:\n\n> quoted\n", "above the line that introduces the quote")
    }

    /// A reply signed at the very end: the block leaves and comes back under the quote.
    func testReplySignedAtTheEnd() throws {
        let (model, _) = try compose(.reply, choices { $0.position = .atEnd })
        XCTAssertEqual(model.draft.markdown, "\n\nAnna wrote:\n\n> quoted\n\n-- \nGleb")
        model.setMarkdown("Hi\n\nAnna wrote:\n\n> quoted\n\n-- \nGleb")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "Hi\n\nAnna wrote:\n\n> quoted")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Hi\n\nAnna wrote:\n\n> quoted\n\n-- \nGleb")
    }

    /// Where the signature goes in a reply's text, and where it is found.
    func testPlacesInAReply() {
        let after: DraftSignature = DraftSignature(text: "Gleb", position: .afterText)
        let add: (String) -> String = { ComposeDraft.addingSignature(after, to: $0, kind: .reply) }
        XCTAssertEqual(add("Hi\n\n> one\n>\n> two\n"), "Hi\n\n-- \nGleb\n\n> one\n>\n> two\n", "a quote with no introduction")
        XCTAssertEqual(add("Hi\n\n> early\n\nand more"), "Hi\n\n> early\n\nand more\n\n-- \nGleb", "no quote ends the text: last")
        XCTAssertEqual(add("Hi\n\n-- \nGleb\n\n> quoted"), "Hi\n\n-- \nGleb\n\n> quoted", "never twice")
        XCTAssertEqual(ComposeDraft.addingSignature(.none, to: "Hi", kind: .new), "Hi")
        XCTAssertEqual(ComposeDraft.removingSignature(.none, from: "Hi\n\n-- \nGleb"), "Hi\n\n-- \nGleb")
        XCTAssertEqual(ComposeDraft.removingSignature(after, from: "Hi\n\n-- \nGleb\n\nP.S. one more thing"), "Hi\n\nP.S. one more thing")
    }

    /// A signature edited by hand is left alone, with the rest of the text.
    func testAnEditedSignatureIsLeftAlone() throws {
        let (model, _) = try compose(.new, Self.standard)
        model.setMarkdown("Hello\n\n-- \nGleb V.\nRimu")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "Hello\n\n-- \nGleb V.\nRimu")
        XCTAssertFalse(model.addsSignature, "the box still changes")
        model.setMarkdown("Hello\n\nGleb")
        model.setAddsSignature(true)
        XCTAssertEqual(model.draft.markdown, "Hello\n\nGleb\n\n-- \nGleb", "the block is not there, so it is written")
    }

    // MARK: A forward signed at the very end

    /// The signature is not in the text: the window shows it under the
    /// original while the box is ticked, and the draft says what to send.
    func testForwardSignedAtTheEndShowsTheSignatureWhileTicked() throws {
        let (model, _) = try compose(.forward, choices { $0.position = .atEnd })
        XCTAssertEqual(model.draft.markdown, "\n\n")
        XCTAssertEqual(model.signatureAfterOriginal, "Gleb")
        XCTAssertEqual(model.info().addsSignature, true)
        model.setAddsSignature(false)
        XCTAssertNil(model.signatureAfterOriginal)
        XCTAssertEqual(model.draft.markdown, "\n\n", "the text is not touched")
        XCTAssertEqual(model.info().addsSignature, false)
        model.setAddsSignature(true)
        XCTAssertEqual(model.signatureAfterOriginal, "Gleb")
        XCTAssertTrue(model.isUntouched)
    }

    /// An account that does not sign forwards: ticking adds it after the original once.
    func testForwardNotSignedByTheAccountCanBeSignedOnce() throws {
        let (model, _) = try compose(.forward, choices { $0.position = .atEnd; $0.onForwards = false })
        XCTAssertNil(model.signatureAfterOriginal)
        XCTAssertEqual(model.info().addsSignature, false)
        model.setAddsSignature(true)
        XCTAssertEqual(model.signatureAfterOriginal, "Gleb")
        XCTAssertEqual(model.info().addsSignature, true)
        XCTAssertEqual(model.draft.markdown, "\n\n")
    }

    /// Nothing shows under the original when the signature is in the text,
    /// and removing the original writes a ticked signature into the text.
    func testSignatureUnderTheOriginalFollowsTheText() throws {
        let (after, _) = try compose(.forward, Self.standard)
        XCTAssertNil(after.signatureAfterOriginal, "after the text: it is in the text")
        XCTAssertEqual(after.draft.markdown, "\n\n-- \nGleb")

        let (model, _) = try compose(.forward, choices { $0.position = .atEnd })
        model.setMarkdown("FYI\n\n-- \nGleb")
        XCTAssertNil(model.signatureAfterOriginal, "the text already carries it, so the core adds nothing")
        model.setMarkdown("FYI")
        model.setAddsSignature(false)
        model.removeQuotedOriginal()
        XCTAssertEqual(model.draft.markdown, "FYI", "unticked: nothing is written")

        let (ticked, _) = try compose(.forward, choices { $0.position = .atEnd })
        ticked.setMarkdown("FYI")
        ticked.removeQuotedOriginal()
        XCTAssertEqual(ticked.draft.markdown, "FYI\n\n-- \nGleb")
        XCTAssertNil(ticked.signatureAfterOriginal)
    }

    /// The card gives the signature under it its lines, up to the limit.
    func testSignatureUnderTheOriginalTakesItsLines() {
        let line: CGFloat = Typography.messageEditorLineHeight
        XCTAssertEqual(ComposeSignatureText.height(of: nil), 0)
        XCTAssertEqual(ComposeSignatureText.height(of: "Gleb"), line)
        XCTAssertEqual(ComposeSignatureText.height(of: "Gleb Vodovozov\nwork.example"), 2 * line)
        XCTAssertEqual(
            ComposeSignatureText.height(of: Array(repeating: "x", count: 20).joined(separator: "\n")),
            CGFloat(ComposeSignatureText.maxLines) * line)
        XCTAssertEqual(ComposeForwardedOriginal.maxHeight(inPane: 478), 202)
        XCTAssertEqual(
            ComposeForwardedOriginal.maxHeight(inPane: 478, signatureHeight: 22), 185, "the signature takes its height and a 12 pt gap")
    }

    // MARK: Changing the sending account

    /// Another account starts over with its own switch, in a compose window.
    func testSwitchingAccountsStartsTheChoiceOver() throws {
        let (model, _) = try compose(.new, Self.standard)
        model.setMarkdown("Hello\n\n-- \nGleb")
        model.setAddsSignature(false)
        XCTAssertEqual(model.draft.markdown, "Hello")
        model.setAccount(2)
        XCTAssertTrue(model.addsSignature, "the second account signs new mail")
        XCTAssertEqual(model.draft.markdown, "Hello\n\n-- \nTwo")

        let (other, _) = try compose(.new, choices { $0.onNew = false })
        other.setAddsSignature(true)
        XCTAssertEqual(other.draft.markdown, "\n\n-- \nGleb")
        other.setAccount(2)
        other.setAccount(1)
        XCTAssertFalse(other.addsSignature, "back on the first account, which does not sign new mail")
        XCTAssertEqual(other.draft.markdown, "")
    }

    // MARK: Quick reply

    /// Unticked, a quick reply is written and sent without the signature.
    func testQuickReplySendsWithoutTheSignatureWhenUnticked() async throws {
        let (model, service) = await openConversation(Self.standard)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.showsSignatureCheckbox)
        XCTAssertTrue(quick.addsSignature)
        quick.setUserText("Hi")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nGleb\n\n> quoted 1")
        quick.setAddsSignature(false)
        XCTAssertEqual(quick.userText, "Hi")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n> quoted 1")
        await model.sendQuickReply()
        let sent: DraftInfo = try XCTUnwrap(service.sentDrafts.last)
        XCTAssertEqual(sent.markdown, "Hi\n\n> quoted 1")
        XCTAssertEqual(sent.addsSignature, false)
    }

    /// Ticked, it is sent with the signature, also when the account does not sign replies.
    func testQuickReplySendsWithTheSignatureWhenTicked() async throws {
        let (model, service) = await openConversation(choices { $0.onReplies = false })
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.showsSignatureCheckbox, "the account has a signature")
        XCTAssertFalse(quick.addsSignature)
        quick.setUserText("Hi")
        quick.setAddsSignature(true)
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nGleb\n\n> quoted 1")
        await model.sendQuickReply()
        let sent: DraftInfo = try XCTUnwrap(service.sentDrafts.last)
        XCTAssertEqual(sent.markdown, "Hi\n\n-- \nGleb\n\n> quoted 1")
        XCTAssertEqual(sent.addsSignature, true)
    }

    /// A quick-reply forward signed at the very end tells the core what to do.
    func testQuickReplyForwardSignedAtTheEndSendsItsChoice() async throws {
        let (model, service) = await openConversation(choices { $0.position = .atEnd })
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("FYI")
        quick.compose.typeAddress("anna@example.org,", in: .to)
        XCTAssertTrue(quick.addsSignature)
        quick.setAddsSignature(false)
        XCTAssertEqual(quick.compose.draft.markdown, "FYI\n\n", "the signature was never in the text")
        await model.sendQuickReply()
        let sent: DraftInfo = try XCTUnwrap(service.sentDrafts.last)
        XCTAssertEqual(sent.addsSignature, false)
        XCTAssertNotNil(sent.quoted)
    }

    /// Off and on again leaves a quick reply untouched; the From menu starts
    /// the choice over; "Full editor" carries it.
    func testQuickReplyChoiceFollowsTheAccountAndTheFullEditor() async throws {
        let (model, _) = await openConversation(Self.standard)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setAddsSignature(false)
        XCTAssertFalse(quick.compose.isUntouched)
        quick.setAddsSignature(true)
        XCTAssertTrue(quick.compose.isUntouched)

        quick.setUserText("Hi")
        quick.setAddsSignature(false)
        quick.chooseFrom(accountID: 2, email: "two@example.com")
        XCTAssertTrue(quick.addsSignature, "the second account signs replies")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nTwo\n\n> quoted 1")

        quick.setAddsSignature(false)
        model.openQuickReplyInFullEditor()
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertFalse(window.addsSignature)
        XCTAssertEqual(window.draft.markdown, "Hi\n\n> quoted 1")
        window.setAddsSignature(true)
        XCTAssertEqual(window.draft.markdown, "Hi\n\n-- \nTwo\n\n> quoted 1")
    }

    /// The choice stays between Reply and Reply all and starts over between a reply and a forward.
    func testQuickReplyChoiceAcrossModes() async throws {
        let (model, _) = await openConversation(Self.standard)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hi")
        quick.setAddsSignature(false)
        await model.setQuickReplyMode(.replyAll)
        XCTAssertFalse(quick.addsSignature)
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n> quoted 1")
        await model.setQuickReplyMode(.forward)
        XCTAssertTrue(quick.addsSignature, "a forward starts with the account's switch for forwards")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n-- \nGleb")
    }

    /// A quick reply saved without the signature comes back without it.
    func testSavedQuickReplyKeepsItsChoice() async throws {
        let (model, service) = await openConversation(Self.standard)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hi")
        quick.setAddsSignature(false)
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertEqual(try service.loadDraft(draftId: draftID).addsSignature, false)

        model.closeQuickReply()
        await model.refreshDrafts()
        model.reader.dropQuickReply()
        await model.open(1)
        await model.loadSavedQuickReply(in: model.reader)
        let restored: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertFalse(restored.addsSignature)
        XCTAssertTrue(restored.hasTail)
        XCTAssertEqual(restored.userText, "Hi", "the box holds only what was typed")
        restored.setAddsSignature(true)
        XCTAssertEqual(restored.compose.draft.markdown, "Hi\n\n-- \nGleb\n\n> quoted 1")
    }

    // MARK: Wording

    /// The checkbox's title.
    func testWording() {
        XCTAssertEqual(SignatureText.addToMessage, "Add signature")
    }
}
