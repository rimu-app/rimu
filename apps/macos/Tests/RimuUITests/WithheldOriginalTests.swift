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

    /// The names of a draft's attachments.
    ///
    /// - Parameter quick: The quick reply.
    /// - Returns: The names, in order.
    private func files(_ quick: QuickReplyModel) -> [String] {
        quick.compose.draft.attachments.map(\.filename)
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

    /// Closing and opening the lock while the original is read takes it out
    /// of the answer, for good: the draft is as unlocked as when it was asked
    /// for, but that was another choice.
    func testAnOriginalDoesNotComeBackAfterTheLockWasOpened() async throws {
        for mode in [QuickReplyMode.reply, .forward] {
            let service: FakeMailService = makeService()
            let (_, quick) = try await makeBox(service, mode)
            quick.compose.draft.to = "ann@example.net, "
            quick.setUserText("FYI")
            let hold: HeldCall = HeldCall()
            let reads: LockedBox<Int> = LockedBox(0)
            service.encryptionStore.onOriginal {
                var index: Int = 0
                reads.update { (index, $0) = ($0, $0 + 1) }
                if index == 0 { hold.wait() }
            }
            let including: Task<Void, Never> = Task { await quick.toggleEncryptedOriginal() }
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            await quick.toggleEncryption()
            XCTAssertTrue(quick.compose.draft.encrypts && quick.compose.sendsEncryptedOriginal, "\(mode)")
            await quick.toggleEncryption()
            XCTAssertFalse(quick.compose.draft.encrypts, "\(mode)")
            hold.release()
            await including.value

            XCTAssertNil(quick.compose.draft.quoted, "\(mode)")
            XCTAssertEqual(files(quick), [], "\(mode)")
            XCTAssertFalse(quick.compose.draft.subject.contains("Message 1"), "\(mode)")
            await quick.compose.saveNow()
            let saved: DraftInfo = try XCTUnwrap(service.drafts().first.flatMap { service.savedDraft($0.id) })
            XCTAssertTrue(!saved.encrypt && saved.quoted == nil && saved.attachments.isEmpty, "\(mode)")
            await quick.toggleEncryptedOriginal()
            XCTAssertTrue(quick.compose.sendsEncryptedOriginal, "asked for anew: \(mode)")
        }
    }

    /// Nor does a removal that is late undo what was chosen after it.
    func testALateRemovalKeepsALaterChoice() async throws {
        let service: FakeMailService = makeService()
        try await saveLockedForward(service)
        service.encryptionStore.onOriginal { throw RimuError.NotFound(message: "not now") }
        let (_, quick) = try await makeBox(service, nil)
        let hold: HeldCall = HeldCall()
        let reads: LockedBox<Int> = LockedBox(0)
        service.encryptionStore.onOriginal {
            var index: Int = 0
            reads.update { (index, $0) = ($0, $0 + 1) }
            if index == 0 { hold.wait() }
        }
        let opening: Task<Void, Never> = Task { await quick.toggleEncryption() }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        await quick.toggleEncryption()
        XCTAssertFalse(quick.compose.draft.encrypts)
        await quick.toggleEncryption()
        XCTAssertTrue(quick.compose.draft.encrypts && quick.compose.sendsEncryptedOriginal)
        hold.release()
        await opening.value
        XCTAssertTrue(quick.compose.draft.encrypts && quick.compose.sendsEncryptedOriginal)
        XCTAssertEqual(files(quick), ["mine.txt", "terms.txt", "plan.png"])
    }

    // MARK: Files of unknown origin

    /// Save a locked forward with the original in it.
    ///
    /// - Parameter service: The fake to save it in.
    private func saveLockedForward(_ service: FakeMailService) async throws {
        let (_, quick) = try await makeBox(service, .forward)
        quick.setUserText("FYI")
        quick.compose.attach([IncomingFile(filename: "mine.txt", mime: "text/plain", data: Data("mine".utf8))])
        await quick.toggleEncryption()
        XCTAssertEqual(files(quick), ["mine.txt", "terms.txt", "plan.png"])
        await quick.compose.saveNow()
    }

    /// Files that could not be told apart when the draft was opened are told
    /// apart before it becomes a reply.
    func testARestoredForwardAsksForItsFilesAgain() async throws {
        let service: FakeMailService = makeService()
        try await saveLockedForward(service)
        service.encryptionStore.onOriginal { throw RimuError.NotFound(message: "not now") }
        let (app, quick) = try await makeBox(service, nil)
        service.encryptionStore.onOriginal(nil)
        await app.setQuickReplyMode(.reply)
        XCTAssertEqual(quick.mode, .reply)
        XCTAssertEqual(files(quick), ["mine.txt"])
        XCTAssertFalse(quick.compose.draft.mayHoldOriginal)
        await quick.toggleEncryption()
        XCTAssertFalse(quick.compose.draft.encrypts)
        XCTAssertEqual(files(quick), ["mine.txt"])
        XCTAssertEqual(quick.userText, "FYI")
    }

    /// When they still cannot be, the reply stays locked until the user was
    /// asked to check it, also after it was saved and opened again.
    func testFilesOfUnknownOriginKeepTheLockClosedUntilTheyAreChecked() async throws {
        let service: FakeMailService = makeService()
        try await saveLockedForward(service)
        service.encryptionStore.onOriginal { throw RimuError.NotFound(message: "not now") }
        let (app, quick) = try await makeBox(service, nil)
        await app.setQuickReplyMode(.reply)
        XCTAssertEqual(files(quick), ["mine.txt", "terms.txt", "plan.png"], "nothing of the user's is lost")
        XCTAssertTrue(quick.compose.draft.encrypts && quick.compose.draft.mayHoldOriginal)
        await quick.compose.saveNow()

        service.encryptionStore.onOriginal(nil)
        let (_, again) = try await makeBox(service, nil)
        await again.toggleEncryption()
        XCTAssertTrue(again.compose.draft.encrypts)
        XCTAssertEqual(again.compose.attachmentNotice, "Check the text, subject and attachments")
        await again.toggleEncryption()
        XCTAssertFalse(again.compose.draft.encrypts || again.compose.draft.mayHoldOriginal)
    }

    /// A readable forward with the original in it does not become another
    /// answer while its files cannot be told apart: they were chosen for this
    /// one. With the original taken out the user was asked to check the rest.
    func testAReadableForwardStaysOneWhileItsFilesAreOfUnknownOrigin() async throws {
        for error in [RimuError.NotFound(message: "not now"), nil] {
            let service: FakeMailService = makeService()
            let (_, first) = try await makeBox(service, .forward)
            first.setUserText("FYI")
            first.compose.attach([IncomingFile(filename: "mine.txt", mime: "text/plain", data: Data("mine".utf8))])
            await first.toggleEncryptedOriginal()
            await first.compose.saveNow()
            service.encryptionStore.onOriginal { throw RimuError.NotFound(message: "not now") }
            let (app, quick) = try await makeBox(service, nil)
            if error == nil {
                service.encryptionStore.onOriginal(nil)
            }
            for mode in [QuickReplyMode.reply, .replyAll] {
                let before: ComposeDraft = quick.compose.draft
                await app.setQuickReplyMode(mode)
                guard error != nil else {
                    XCTAssertEqual(quick.mode, mode)
                    XCTAssertEqual(files(quick), ["mine.txt"])
                    continue
                }
                XCTAssertEqual(quick.mode, .forward)
                XCTAssertEqual(quick.compose.draft, before)
                XCTAssertTrue(app.notice?.hasPrefix("Could not start the reply: ") == true, app.notice ?? "no notice")
            }
            guard error != nil else { continue }
            await quick.toggleEncryptedOriginal()
            XCTAssertEqual(quick.compose.attachmentNotice, "Check the subject and attachments")
            await app.setQuickReplyMode(.reply)
            XCTAssertEqual(quick.mode, .reply)
            XCTAssertEqual(files(quick), ["mine.txt", "terms.txt"], "what the user left in")
        }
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
