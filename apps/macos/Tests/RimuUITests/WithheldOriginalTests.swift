import RimuCore
import XCTest

@testable import RimuUI

/// What was inside an encrypted message goes out unencrypted only as the user
/// chose it: to the people it was chosen for, and never because nobody can
/// tell any more which parts of a draft it is.
@MainActor
final class WithheldOriginalTests: XCTestCase {
    /// The quick reply fixture with message 1 encrypted, its file "terms.txt"
    /// and an image its text shows, and a key of the user's own.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.setRepliesCarryOriginal(true)
        service.setAttachments([AttachmentFile(filename: "terms.txt", mime: "application/octet-stream", data: Data("4,200 euros".utf8))], for: 1)
        service.addForwardInlineImage(messageID: 1, cid: "plan@example.com", filename: "plan.png")
        service.encryptionStore.setOpens(1)
        service.outgoingEncryptionStore.setSender("me@example.com", .pgp)
        return service
    }

    /// An app over the fake with the quick reply open.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - mode: How it answers message 1; `nil` restores the saved draft.
    /// - Returns: The app and its quick reply.
    private func makeBox(_ service: FakeMailService, _ mode: QuickReplyMode?) async throws -> (AppModel, QuickReplyModel) {
        let app: AppModel = await QuickReplyFixtures.makeModel(service)
        await app.openQuickReply(mode)
        let quick: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
        await quick.compose.encryption.task?.value
        return (app, quick)
    }

    // MARK: An original that is being read

    /// Ask for the original of a readable reply, change the reply while it
    /// is read, then let it come.
    ///
    /// - Parameter change: The change.
    /// - Returns: The quick reply afterwards.
    private func including(
        whileRead change: (AppModel, QuickReplyModel) async -> Void
    ) async throws -> QuickReplyModel {
        let service: FakeMailService = makeService()
        let (app, quick) = try await makeBox(service, .reply)
        let hold: HeldCall = HeldCall()
        service.encryptionStore.onOriginal { hold.wait() }
        let including: Task<Void, Never> = Task { await quick.toggleEncryptedOriginal() }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        await change(app, quick)
        hold.release()
        await including.value
        return quick
    }

    /// It was asked for an answer to one person, and does not go to others.
    func testAnOriginalAskedForAReplyStaysOutOfAReplyAll() async throws {
        let quick: QuickReplyModel = try await including { app, _ in await app.setQuickReplyMode(.replyAll) }
        XCTAssertEqual(quick.mode, .replyAll)
        XCTAssertTrue(quick.compose.draft.cc.contains("carl@example.com"))
        XCTAssertNil(quick.compose.draft.quoted)
        XCTAssertEqual(quick.compose.draft.subject, "Re: Encrypted message")
        XCTAssertTrue(quick.compose.leavesOutEncryptedOriginal, "it can be asked for again")
        await quick.toggleEncryptedOriginal()
        XCTAssertTrue(quick.compose.sendsEncryptedOriginal)
    }

    /// The same for somebody added by hand in any field, and for a lock
    /// that was closed; with somebody taken out it still goes in.
    func testAnOriginalAskedForGoesOnlyToThoseItWasAskedFor() async throws {
        for field in [\ComposeDraft.to, \.cc, \.bcc] {
            let quick: QuickReplyModel = try await including { _, quick in
                quick.compose.draft[keyPath: field] += "olga@example.com, "
            }
            XCTAssertNil(quick.compose.draft.quoted)
            XCTAssertEqual(quick.compose.draft.subject, "Re: Encrypted message")
        }
        let locked: QuickReplyModel = try await including { _, quick in quick.compose.draft.encrypts = true }
        XCTAssertNil(locked.compose.draft.quoted)
        let fewer: QuickReplyModel = try await including { _, quick in quick.compose.draft.to = "" }
        XCTAssertNotNil(fewer.compose.draft.quoted)
        let same: QuickReplyModel = try await including { _, quick in quick.setUserText("Agreed.") }
        XCTAssertNotNil(same.compose.draft.quoted)
    }

    // MARK: A draft from another Mac

    /// A compose window over a locked draft that came from the server.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - quoted: Its original, when it is apart from the text.
    ///   - answers: The message it answers, if known.
    /// - Returns: The model.
    private func makeServerDraft(
        _ service: FakeMailService, quoted: QuotedOriginal?, answers: UInt64?
    ) throws -> ComposeModel {
        var draft: ComposeDraft = ComposeDraft(
            accountID: 1, to: "ann@example.net, ", subject: "Re: The door", markdown: "Thank you.\n\n> 4471", inReplyTo: answers)
        draft.encrypts = true
        draft.quoted = quoted
        draft.answersEncrypted = quoted != nil
        draft.mayHoldOriginal = quoted == nil
        return ComposeModel(
            draft: draft, accounts: try service.accounts(), initialFocus: .body, service: service,
            autosaveDelay: .seconds(3600))
    }

    /// The lock of a draft that may hold an original opens with the second
    /// click, and what is saved before that stays encrypted.
    func testALockedDraftFromAnotherMacIsCheckedFirst() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try makeServerDraft(service, quoted: nil, answers: 1)
        await model.encryption.task?.value
        await model.toggleEncryption()
        XCTAssertTrue(model.info().encrypt && model.info().mayHoldOriginal)
        XCTAssertEqual(model.attachmentNotice, "Check the text, subject and attachments")
        XCTAssertEqual(model.encryptionLock.map { $0 == .open }, false)
        await model.toggleEncryption()
        XCTAssertFalse(model.info().encrypt || model.info().mayHoldOriginal)
        XCTAssertEqual(model.draft.markdown, "Thank you.\n\n> 4471", "approved as it is")
        // Closed and opened again, there is nothing more to ask.
        await model.toggleEncryption()
        await model.toggleEncryption()
        XCTAssertFalse(model.draft.encrypts)
    }

    /// With the original apart it goes with the first click; the lock waits
    /// for the second when the message answered is not here to tell the rest.
    func testAnOriginalApartGoesWhenTheLockOpens() async throws {
        let service: FakeMailService = makeService()
        let original: EncryptedOriginal = try XCTUnwrap(try service.encryptedOriginal(messageId: 1, kind: .reply))
        let known: ComposeModel = try makeServerDraft(service, quoted: original.quoted, answers: 1)
        await known.encryption.task?.value
        await known.toggleEncryption()
        XCTAssertNil(known.draft.quoted)
        XCTAssertFalse(known.draft.encrypts)

        let unknown: ComposeModel = try makeServerDraft(service, quoted: original.quoted, answers: nil)
        await unknown.encryption.task?.value
        await unknown.toggleEncryption()
        XCTAssertNil(unknown.draft.quoted)
        XCTAssertTrue(unknown.draft.encrypts && unknown.draft.mayHoldOriginal)
        XCTAssertEqual(unknown.attachmentNotice, "Check the subject and attachments")
        await unknown.toggleEncryption()
        XCTAssertFalse(unknown.draft.encrypts)
    }
}
