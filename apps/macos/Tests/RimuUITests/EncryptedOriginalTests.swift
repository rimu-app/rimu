import RimuCore
import XCTest

@testable import RimuUI

/// An answer to encrypted mail starts without the original; "Include
/// unencrypted" puts it in, with its subject and files, and "Remove" or
/// another mode takes all of it out again.
@MainActor
final class EncryptedOriginalTests: XCTestCase {
    /// The quick reply fixture with message 1 (the newest) encrypted, its
    /// file "terms.txt" and an image its text shows.
    ///
    /// - Parameter atEnd: Whether the account signs replies and forwards, at the very end.
    /// - Returns: The fake.
    private func makeService(atEnd: Bool = false) -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(
            id: 1, email: "me@example.com", signature: "Gleb",
            signatureOptions: SignatureChoices(
                onNew: true, onReplies: true, onForwards: true, position: atEnd ? .atEnd : .afterText))
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.setRepliesCarryOriginal(true)
        service.setAttachments([AttachmentFile(filename: "terms.txt", mime: "application/octet-stream", data: Data("4,200 euros".utf8))], for: 1)
        service.addForwardInlineImage(messageID: 1, cid: "plan@example.com", filename: "plan.png")
        service.encryptionStore.setOpens(1)
        return service
    }

    /// A compose window's model for an answer to message 1.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - kind: How it is answered.
    /// - Returns: The model.
    private func answer(_ service: FakeMailService, _ kind: AnswerKind) throws -> ComposeModel {
        let accounts: [AccountInfo] = try service.accounts()
        let info: DraftInfo
        let mail: DraftKind
        switch kind {
        case .reply:
            info = try service.replyDraft(messageId: 1, replyAll: false)
            mail = .reply
        case .forward:
            info = try service.forwardDraft(messageId: 1)
            mail = .forward
        }
        let signature: DraftSignature = accounts[0].draftSignature(
            for: mail.layout(originalApart: info.quoted != nil), adds: true)
        return ComposeModel(
            draft: ComposeDraft.answering(info, signature: signature), accounts: accounts, initialFocus: .body,
            service: service, autosaveDelay: .seconds(3600))
    }

    /// The names of a draft's attachments.
    ///
    /// - Parameter model: The draft's model.
    /// - Returns: The names, in order.
    private func files(_ model: ComposeModel) -> [String] {
        model.draft.attachments.map(\.filename)
    }

    // MARK: Compose window

    /// Both kinds of answer: nothing of the original at first, all of it
    /// after "Include unencrypted", and nothing again after "Remove".
    func testTheOriginalGoesInAndOutWhole() async throws {
        for atEnd in [false, true] {
            for kind: AnswerKind in [.reply, .forward] {
                let model: ComposeModel = try answer(makeService(atEnd: atEnd), kind)
                let prefix: String = kind == .reply ? "Re: " : "Fwd: "
                let start: ComposeDraft = model.draft
                XCTAssertTrue(model.leavesOutEncryptedOriginal)
                XCTAssertFalse(model.sendsEncryptedOriginal)
                XCTAssertEqual(start.subject, prefix + "Encrypted message")
                XCTAssertEqual(start.markdown, "\n\n-- \nGleb", "nothing is there for the core to sign after")

                await model.includeEncryptedOriginal()
                XCTAssertTrue(model.sendsEncryptedOriginal)
                XCTAssertNotNil(model.draft.quoted)
                XCTAssertNotEqual(model.draft.subject, start.subject)
                XCTAssertTrue(model.draft.subject.hasPrefix(prefix))
                XCTAssertEqual(files(model), kind == .reply ? [] : ["terms.txt", "plan.png"])
                XCTAssertEqual(model.signatureAfterOriginal, atEnd ? "Gleb" : nil)
                XCTAssertEqual(model.draft.markdown.contains("Gleb"), !atEnd, "it is written once")
                await model.renderQuoted()
                XCTAssertEqual(model.quotedCaption?.hasSuffix(" · not encrypted"), true)

                await model.removeEncryptedOriginal()
                XCTAssertEqual(model.draft, start)
                XCTAssertNil(model.quotedCaption)
                XCTAssertNil(model.signatureAfterOriginal)
            }
        }
    }

    /// The user's own subject, text and files are not touched.
    func testWhatTheUserWroteStays() async throws {
        let model: ComposeModel = try answer(makeService(), .forward)
        model.setSubject("For Olga")
        model.setMarkdown("See below.\n\n-- \nGleb")
        model.attach([IncomingFile(filename: "mine.txt", mime: "text/plain", data: Data("mine".utf8))])
        await model.includeEncryptedOriginal()
        XCTAssertEqual(model.draft.subject, "For Olga")
        XCTAssertEqual(files(model), ["mine.txt", "terms.txt", "plan.png"])
        await model.removeEncryptedOriginal()
        XCTAssertEqual(model.draft.subject, "For Olga")
        XCTAssertEqual(model.draft.markdown, "See below.\n\n-- \nGleb")
        XCTAssertEqual(files(model), ["mine.txt"])
    }

    /// In a draft opened again, "Remove" still finds the original's files.
    func testRemoveWorksInADraftOpenedAgain() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try answer(service, .forward)
        await model.includeEncryptedOriginal()
        func reopened() throws -> ComposeModel {
            ComposeModel(
                draft: ComposeDraft(info: model.info()), accounts: try service.accounts(), initialFocus: .body,
                service: service, autosaveDelay: .seconds(3600))
        }
        let again: ComposeModel = try reopened()
        await again.removeEncryptedOriginal()
        XCTAssertEqual(files(again), [])
        XCTAssertEqual(again.draft.subject, "Fwd: Encrypted message")

        // The key is gone: the original goes, the user is asked to check the rest.
        let keyless: ComposeModel = try reopened()
        service.encryptionStore.setOpens(1, false)
        await keyless.removeEncryptedOriginal()
        XCTAssertNil(keyless.draft.quoted)
        XCTAssertEqual(files(keyless), ["terms.txt"])
        XCTAssertEqual(keyless.attachmentNotice, "Check the subject and attachments")
    }

    /// An original that cannot be read or is too large changes nothing and says why.
    func testAnOriginalThatCannotGoIn() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try answer(service, .forward)
        let start: ComposeDraft = model.draft
        service.setAttachments([AttachmentFile(filename: "film.mov", mime: "application/octet-stream", data: Data(count: ComposeModel.maxBytes + 1))], for: 1)
        await model.includeEncryptedOriginal()
        XCTAssertEqual(model.draft, start)
        XCTAssertEqual(model.attachmentNotice?.hasPrefix("Too large: "), true)

        service.encryptionStore.setOpens(1, false)
        await model.includeEncryptedOriginal()
        XCTAssertEqual(model.draft, start)
        XCTAssertEqual(model.attachmentNotice?.hasPrefix("Could not include the original: "), true)
        XCTAssertFalse(model.isAdding)
    }

    /// Mail that was not encrypted is answered as before.
    func testOtherMailHasNoSuchRow() throws {
        let service: FakeMailService = makeService()
        service.encryptionStore.setOpens(1, false)
        let model: ComposeModel = try answer(service, .reply)
        XCTAssertNotNil(model.draft.quoted)
        XCTAssertFalse(model.leavesOutEncryptedOriginal)
        XCTAssertFalse(model.sendsEncryptedOriginal)
    }

    /// A forward from the full compose window is saved with its link, so it
    /// is known to answer encrypted mail when it is opened again.
    func testAForwardFromTheComposeWindowIsLinked() async throws {
        let app: AppModel = await QuickReplyFixtures.makeModel(makeService())
        await app.forward(1)
        let compose: ComposeModel = try XCTUnwrap(app.compose.models.first?.value)
        XCTAssertTrue(compose.leavesOutEncryptedOriginal)
        XCTAssertEqual(compose.forwardOf, 1)
        await app.forward(2)
        let other: ComposeModel = try XCTUnwrap(app.compose.models.values.first { $0.id != compose.id })
        XCTAssertNil(other.forwardOf)
    }

    // MARK: Quick reply

    /// The box: the row's link puts the original in and takes it out, and
    /// the text the user typed stays the box's.
    func testTheQuickReplyTogglesTheOriginal() async throws {
        for atEnd in [false, true] {
            let app: AppModel = await QuickReplyFixtures.makeModel(makeService(atEnd: atEnd))
            await app.openQuickReply(.reply)
            let quick: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
            XCTAssertTrue(quick.compose.leavesOutEncryptedOriginal)
            XCTAssertTrue(quick.compose.isUntouched)
            quick.setUserText("Agreed.")
            let before: ComposeDraft = quick.compose.draft
            await quick.toggleEncryptedOriginal()
            XCTAssertTrue(quick.compose.sendsEncryptedOriginal)
            XCTAssertEqual(quick.compose.draft.markdown, "Agreed." + quick.tail)
            XCTAssertEqual(quick.tail, atEnd ? "\n\n" : "\n\n-- \nGleb")
            await quick.toggleEncryptedOriginal()
            XCTAssertEqual(quick.compose.draft, before)
            XCTAssertEqual(quick.userText, "Agreed.")
        }
    }

    /// Another mode leaves the original out again, with the files that came with it.
    func testAnotherModeDropsTheOriginalsFiles() async throws {
        let app: AppModel = await QuickReplyFixtures.makeModel(makeService())
        await app.openQuickReply(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
        await quick.toggleEncryptedOriginal()
        XCTAssertEqual(files(quick.compose), ["terms.txt", "plan.png"])
        await app.setQuickReplyMode(.reply)
        XCTAssertEqual(quick.mode, .reply)
        XCTAssertTrue(quick.compose.leavesOutEncryptedOriginal)
        XCTAssertEqual(files(quick.compose), [])
        XCTAssertEqual(quick.compose.draft.subject, "Re: Encrypted message")
    }

    /// The same in a box restored from its saved draft.
    func testARestoredBoxKnowsTheOriginalsFiles() async throws {
        let service: FakeMailService = makeService()
        let app: AppModel = await QuickReplyFixtures.makeModel(service)
        await app.openQuickReply(.forward)
        let first: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
        first.setUserText("FYI")
        await first.toggleEncryptedOriginal()
        await first.compose.saveNow()

        let later: AppModel = await QuickReplyFixtures.makeModel(service)
        await later.openQuickReply(nil)
        let quick: QuickReplyModel = try XCTUnwrap(later.reader.quickReply)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertEqual(quick.userText, "FYI")
        XCTAssertTrue(quick.compose.sendsEncryptedOriginal)
        await later.setQuickReplyMode(.reply)
        XCTAssertEqual(files(quick.compose), [])
        XCTAssertNil(quick.compose.draft.quoted)
    }
}
