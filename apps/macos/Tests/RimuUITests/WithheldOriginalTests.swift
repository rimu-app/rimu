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

    /// Send the open quick reply.
    ///
    /// - Parameters:
    ///   - app: The app.
    ///   - service: Its fake.
    /// - Returns: What the core was given to send.
    private func send(_ app: AppModel, _ service: FakeMailService) async throws -> DraftInfo {
        await app.sendQuickReply()
        try await QuickReplyFixtures.waitUntil { !service.sentDrafts.isEmpty }
        return try XCTUnwrap(service.sentDrafts.last)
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
            let (app, quick) = try await makeBox(service, mode)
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
            let generic: String = mode == .reply ? "Re: Encrypted message" : "Fwd: Encrypted message"
            XCTAssertEqual(quick.compose.draft.subject, generic)
            await quick.compose.saveNow()
            let saved: DraftInfo = try XCTUnwrap(service.drafts().first.flatMap { service.savedDraft($0.id) })
            XCTAssertTrue(!saved.encrypt && saved.quoted == nil && saved.attachments.isEmpty, "\(mode)")
            XCTAssertEqual(saved.subject, generic)
            await quick.toggleEncryptedOriginal()
            XCTAssertTrue(quick.compose.sendsEncryptedOriginal, "asked for anew: \(mode)")
            XCTAssertEqual(quick.compose.draft.subject, mode == .reply ? "Re: Subject 1" : "Fwd: Subject 1")
            await quick.toggleEncryptedOriginal()
            let sent: DraftInfo = try await send(app, service)
            XCTAssertTrue(!sent.encrypt && sent.quoted == nil && sent.attachments.isEmpty, "\(mode)")
            XCTAssertEqual(sent.subject, generic)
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
        XCTAssertFalse(again.compose.draft.encrypts)
        XCTAssertTrue(again.compose.draft.mayHoldOriginal, "approved for this answer only")
    }

    /// A readable forward with the original in it does not become another
    /// answer while its files cannot be told apart: they were chosen for this
    /// one.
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
        }
    }

    /// A readable forward whose original was taken out while nobody could
    /// tell its files.
    ///
    /// - Parameter service: The fake; it cannot give the original afterwards.
    /// - Returns: The app and the forward.
    private func makeForwardWithFilesLeft(_ service: FakeMailService) async throws -> (AppModel, QuickReplyModel) {
        let (_, first) = try await makeBox(service, .forward)
        first.setUserText("FYI")
        first.compose.attach([IncomingFile(filename: "mine.txt", mime: "text/plain", data: Data("mine".utf8))])
        await first.toggleEncryptedOriginal()
        await first.compose.saveNow()
        service.encryptionStore.onOriginal { throw RimuError.NotFound(message: "not now") }
        let (app, quick) = try await makeBox(service, nil)
        await quick.toggleEncryptedOriginal()
        XCTAssertEqual(quick.compose.attachmentNotice, "Check the subject and attachments")
        XCTAssertNil(quick.compose.draft.quoted)
        XCTAssertEqual(files(quick), ["mine.txt", "terms.txt"])
        return (app, quick)
    }

    /// Files left by a removal are told apart before they go to somebody
    /// else, as soon as that is possible, also after the draft was saved and opened again.
    func testFilesLeftByARemovalDoNotGoToAnotherAnswer() async throws {
        for isOpenedAgain in [false, true] {
            let service: FakeMailService = makeService()
            var (app, quick) = try await makeForwardWithFilesLeft(service)
            if isOpenedAgain {
                await quick.compose.saveNow()
                (app, quick) = try await makeBox(service, nil)
                XCTAssertEqual(quick.mode, .forward)
            }
            service.encryptionStore.onOriginal(nil)
            await app.setQuickReplyMode(.reply)
            if isOpenedAgain {
                // Which message they are from is not known any more, so the rest is asked about.
                XCTAssertEqual(quick.mode, .forward)
                await app.setQuickReplyMode(.reply)
            }
            XCTAssertEqual(quick.mode, .reply)
            let sent: DraftInfo = try await send(app, service)
            XCTAssertEqual(sent.attachments.map(\.filename), ["mine.txt"], "opened again: \(isOpenedAgain)")
            XCTAssertEqual(sent.subject, "Re: Encrypted message")
            XCTAssertFalse(sent.encrypt)
            XCTAssertEqual(sent.mayHoldOriginal, isOpenedAgain)
        }
    }

    /// While that is not possible, they go along only when the user asks for
    /// the same answer again after the note to check them.
    func testFilesLeftByARemovalGoToAnotherAnswerOnlyWhenApproved() async throws {
        let service: FakeMailService = makeService()
        let (app, quick) = try await makeForwardWithFilesLeft(service)
        for mode in [QuickReplyMode.reply, .replyAll] {
            let before: ComposeDraft = quick.compose.draft
            quick.compose.attachmentNotice = nil
            await app.setQuickReplyMode(mode)
            XCTAssertEqual(quick.mode, .forward, "\(mode) was not asked for before")
            XCTAssertEqual(quick.compose.draft, before)
            XCTAssertNotNil(quick.compose.attachmentNotice)
        }
        // The same with the shortcut, which opens the closed box to show the note.
        app.closeQuickReply()
        await app.openQuickReply(.reply)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertTrue(quick.isOpen)
        await app.setQuickReplyMode(.reply)
        XCTAssertEqual(quick.mode, .reply)
        XCTAssertEqual(files(quick), ["mine.txt", "terms.txt"])
    }

    /// The approval is for one answer. The next one asks again, or leaves the
    /// files out once they can be told apart, also after the draft was opened again.
    func testAnApprovalOfFilesIsForOneAnswer() async throws {
        for isOpenedAgain in [false, true] {
            for isBack in [false, true] {
                let name: String = "opened again: \(isOpenedAgain), original there: \(isBack)"
                let service: FakeMailService = makeService()
                var (app, quick) = try await makeForwardWithFilesLeft(service)
                await app.setQuickReplyMode(.reply)
                await app.setQuickReplyMode(.reply)
                XCTAssertEqual(quick.mode, .reply)
                XCTAssertEqual(files(quick), ["mine.txt", "terms.txt"])
                if isOpenedAgain {
                    await quick.compose.saveNow()
                    (app, quick) = try await makeBox(service, nil)
                    XCTAssertEqual(quick.mode, .reply)
                }
                if isBack {
                    service.encryptionStore.onOriginal(nil)
                }
                await app.setQuickReplyMode(.replyAll)
                guard isBack else {
                    XCTAssertEqual(quick.mode, .reply, name)
                    XCTAssertFalse(quick.compose.draft.cc.contains("carl@example.com"), name)
                    continue
                }
                if isOpenedAgain {
                    XCTAssertEqual(quick.mode, .reply, name)
                    await app.setQuickReplyMode(.replyAll)
                }
                let sent: DraftInfo = try await send(app, service)
                XCTAssertTrue(sent.cc.contains("carl@example.com"), name)
                XCTAssertEqual(sent.attachments.map(\.filename), ["mine.txt"], name)
            }
        }
    }

    /// Files of one message stay unknown when those of another are found:
    /// they are looked up in their own message, and asked about while that
    /// does not open.
    func testFilesOfOneMessageDoNotGoWithAnAnswerToAnother() async throws {
        for (opensFirst, includesSecond) in [(true, true), (true, false), (false, true), (false, false)] {
            let name: String = "first opens: \(opensFirst), second included: \(includesSecond)"
            let service: FakeMailService = makeService()
            service.encryptionStore.setOpens(2)
            service.setAttachments(
                [AttachmentFile(filename: "other.txt", mime: "application/octet-stream", data: Data("other".utf8))], for: 2)
            let (app, quick) = try await makeForwardWithFilesLeft(service)
            await app.openQuickReply(.forward, to: 2)
            await app.openQuickReply(.forward, to: 2)
            XCTAssertEqual(quick.targetID, 2, name)
            quick.compose.draft.to = "new@example.com"
            service.encryptionStore.onOriginal(nil)
            service.encryptionStore.setOpens(1, opensFirst)
            if includesSecond {
                await quick.toggleEncryptedOriginal()
                XCTAssertEqual(files(quick), ["mine.txt", "terms.txt", "other.txt"], name)
            }
            await app.setQuickReplyMode(.replyAll)
            guard opensFirst else {
                XCTAssertEqual(quick.mode, .forward, name)
                XCTAssertEqual(quick.compose.draft.to, "new@example.com", name)
                continue
            }
            XCTAssertEqual(quick.mode, .replyAll, name)
            let sent: DraftInfo = try await send(app, service)
            XCTAssertEqual(sent.attachments.map(\.filename), ["mine.txt"], name)
        }
    }

    /// A request to check the files ends when the box closes: asking for the
    /// same answer when it opens again is not the approval.
    func testClosingTheBoxEndsARequestToCheck() async throws {
        let service: FakeMailService = makeService()
        let (app, quick) = try await makeForwardWithFilesLeft(service)
        await app.setQuickReplyMode(.replyAll)
        XCTAssertEqual(quick.mode, .forward)
        app.closeQuickReply()
        await app.openQuickReply(.replyAll)
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertFalse(quick.compose.draft.cc.contains("carl@example.com"))
        await app.setQuickReplyMode(.replyAll)
        XCTAssertEqual(quick.mode, .replyAll)
    }

    /// Files approved by opening the lock are approved for that answer only too.
    func testOpeningTheLockApprovesFilesForThatAnswer() async throws {
        let service: FakeMailService = makeService()
        try await saveLockedForward(service)
        service.encryptionStore.onOriginal { throw RimuError.NotFound(message: "not now") }
        let (app, quick) = try await makeBox(service, nil)
        await app.setQuickReplyMode(.reply)
        await quick.toggleEncryption()
        await quick.toggleEncryption()
        XCTAssertFalse(quick.compose.draft.encrypts)
        await app.setQuickReplyMode(.replyAll)
        XCTAssertEqual(quick.mode, .reply)
        service.encryptionStore.onOriginal(nil)
        await app.setQuickReplyMode(.replyAll)
        XCTAssertEqual(quick.mode, .replyAll)
        XCTAssertEqual(files(quick), ["mine.txt"])
    }

    /// An original that is included again counts once: it fits when it did
    /// before, and one that does not fit changes nothing.
    func testAnOriginalIncludedAgainCountsItsFilesOnce() async throws {
        for (megabytes, mine, fits) in [(14, 0, true), (14, 12, false)] {
            let service: FakeMailService = makeService()
            service.setAttachments(
                [AttachmentFile(filename: "terms.txt", mime: "application/octet-stream", data: Data(count: megabytes << 20))], for: 1)
            let (_, quick) = try await makeForwardWithFilesLeft(service)
            quick.compose.draft.attachments.append(
                ComposeAttachment(file: DraftFile(filename: "big.bin", mime: "application/octet-stream", data: Data(count: mine << 20), inlineCid: nil)))
            service.encryptionStore.onOriginal(nil)
            let before: ComposeDraft = quick.compose.draft
            await quick.toggleEncryptedOriginal()
            XCTAssertEqual(quick.compose.sendsEncryptedOriginal, fits)
            if fits {
                XCTAssertEqual(files(quick), ["mine.txt", "big.bin", "terms.txt", "plan.png"])
                XCTAssertNil(quick.compose.attachmentNotice)
            } else {
                XCTAssertEqual(quick.compose.draft, before)
                XCTAssertTrue(quick.compose.attachmentNotice?.contains("Too large") == true)
            }
        }
    }

    /// Included again, the original has its files once, and takes all of them out again.
    func testIncludingAgainAfterARemovalThatLeftFiles() async throws {
        let service: FakeMailService = makeService()
        let (_, quick) = try await makeForwardWithFilesLeft(service)
        service.encryptionStore.onOriginal(nil)
        await quick.toggleEncryptedOriginal()
        XCTAssertEqual(files(quick), ["mine.txt", "terms.txt", "plan.png"])
        await quick.toggleEncryptedOriginal()
        XCTAssertEqual(files(quick), ["mine.txt"])
        XCTAssertEqual(quick.compose.draft.subject, "Fwd: Encrypted message")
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
