import AppKit
import RimuCore
import XCTest

@testable import RimuUI

/// The lock of a draft (Figma "71 · Sending encrypted mail"): what it shows,
/// what holds a Send back, and that a closed lock never sends unencrypted.
@MainActor
final class ComposeEncryptionTests: XCTestCase {
    /// Anna's key, learned from mail.
    private static let annaKey: RecipientKeyState = .pgp(
        fingerprint: "41C7D0B39E158F2A41C7D0B39E158F2A41C7D0B3", origin: .senderMail, since: 1_794_441_600, isNew: false)

    /// A fake where me@example.com and Anna have PGP keys.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.outgoingEncryptionStore.setSender("me@example.com", .pgp)
        service.outgoingEncryptionStore.setKey("anna@petrova.studio", Self.annaKey)
        return service
    }

    /// A draft over a fake, the core's first answer in.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - to: The To field.
    ///   - bcc: The Bcc field.
    /// - Returns: The draft.
    private func makeDraft(
        _ service: FakeMailService, to: String = "Anna Petrova <anna@petrova.studio>, ", bcc: String = ""
    ) async throws -> ComposeModel {
        var draft: ComposeDraft = ComposeDraft(accountID: 1, to: to, subject: "Plan")
        draft.bcc = bcc
        draft.markdown = "Hello."
        let model: ComposeModel = ComposeModel(
            draft: draft, accounts: try service.accounts(), initialFocus: .body, service: service,
            autosaveDelay: .seconds(3600))
        model.encryption.reducesMotion = { false }
        model.encryption.announce = { _ in }
        model.remember(Person(name: "Anna Petrova", email: "anna@petrova.studio"))
        model.remember(Person(name: "Tomás Ruiz", email: "t.ruiz@old-domain.example"))
        await model.encryption.task?.value
        return model
    }

    /// Without a key of one's own there is no lock, and `⌥⌘E` does nothing.
    func testNoLockWithoutAKey() async throws {
        let service: FakeMailService = makeService()
        service.outgoingEncryptionStore.setSender("me@example.com", nil)
        let model: ComposeModel = try await makeDraft(service)
        XCTAssertNil(model.encryptionLock)
        XCTAssertEqual(model.handle(.toggleEncryption), .ignored)
        await model.toggleEncryption()
        XCTAssertFalse(model.draft.encrypts)
    }

    /// The lock starts open, closes and opens again, and goes with the message.
    func testTheLockClosesAndOpens() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try await makeDraft(service)
        XCTAssertEqual(model.encryptionLock, .open)
        XCTAssertFalse(model.showsSignedMark)
        await model.toggleEncryption()
        await model.encryption.task?.value
        XCTAssertEqual(model.encryptionLock, .closed)
        XCTAssertTrue(model.showsSignedMark, "encrypted mail is always signed")
        XCTAssertNil(model.encryptionLine)
        XCTAssertTrue(model.info().encrypt)
        await model.toggleEncryption()
        XCTAssertEqual(model.encryptionLock, .open)
        XCTAssertFalse(model.info().encrypt)
        await model.toggleEncryption()
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.map(\.encrypt), [true])
    }

    /// Somebody without a key: the line names them, their chip is red, Send
    /// is held back however often it is pressed, and goes once they are gone.
    func testSomebodyWithoutAKeyHoldsTheSendBack() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try await makeDraft(
            service, to: "Anna Petrova <anna@petrova.studio>, Tomás Ruiz <t.ruiz@old-domain.example>, ")
        await model.toggleEncryption()
        await model.encryption.task?.value
        XCTAssertEqual(model.encryptionLock, .blocked)
        XCTAssertEqual(
            model.encryptionLine, .problem(text: "No key for Tomás Ruiz.", address: "t.ruiz@old-domain.example"))
        XCTAssertEqual(model.chips(in: .to).map(model.lacksKey), [false, true])
        XCTAssertFalse(model.encryption.isHeld)
        for press in 1...3 {
            _ = await model.send()
            XCTAssertEqual(service.sentDrafts.count, 0)
            XCTAssertTrue(model.encryption.isHeld)
            XCTAssertEqual(model.heldSendEffects, press)
        }
        model.draft.to = "Anna Petrova <anna@petrova.studio>, "
        XCTAssertFalse(model.encryption.isHeld, "what held it back is gone")
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.count, 1)
    }

    /// "Don’t encrypt" is the only way to send it unencrypted.
    func testDontEncryptLetsItGo() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try await makeDraft(service, to: "t.ruiz@old-domain.example, ")
        await model.toggleEncryption()
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.count, 0)
        await model.toggleEncryption()
        XCTAssertFalse(model.encryption.isHeld)
        XCTAssertNil(model.encryptionLine)
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.map(\.encrypt), [false])
    }

    /// The keys are asked for again at Send: one that expired since is noticed.
    func testTheKeysAreReadAgainAtSend() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try await makeDraft(service)
        await model.toggleEncryption()
        await model.encryption.task?.value
        XCTAssertEqual(model.encryptionLock, .closed)
        service.outgoingEncryptionStore.setKey("anna@petrova.studio", .missing(problem: .expired))
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.count, 0)
        XCTAssertEqual(model.encryptionLock, .blocked)
    }

    /// With Reduce Motion the line gets its background instead of the shake.
    func testReduceMotionHighlightsTheLine() async throws {
        let model: ComposeModel = try await makeDraft(makeService(), to: "t.ruiz@old-domain.example, ")
        model.encryption.reducesMotion = { true }
        await model.toggleEncryption()
        _ = await model.send()
        XCTAssertEqual(model.heldSendEffects, 0)
        XCTAssertTrue(model.encryption.showsHighlight)
    }

    /// Bcc, one's own unusable key and a certificate: no "Add key…".
    func testWhatNoKeyFileHelps() async throws {
        let hidden: ComposeModel = try await makeDraft(makeService(), bcc: "olga@example.com, ")
        await hidden.toggleEncryption()
        await hidden.encryption.task?.value
        XCTAssertEqual(hidden.encryptionLine, .problem(text: "Encrypted mail can’t have Bcc.", address: nil))
        hidden.draft.bcc = ""
        XCTAssertEqual(hidden.encryptionLock, .closed)

        let service: FakeMailService = makeService()
        service.outgoingEncryptionStore.setSender("me@example.com", .pgp, problem: .expired)
        let expired: ComposeModel = try await makeDraft(service)
        await expired.toggleEncryption()
        await expired.encryption.task?.value
        XCTAssertEqual(expired.encryptionLock, .blocked)
        guard case .problem(_, nil) = expired.encryptionLine else {
            return XCTFail("\(String(describing: expired.encryptionLine))")
        }

        service.outgoingEncryptionStore.setSender("me@example.com", .smime)
        let smime: ComposeModel = try await makeDraft(service, to: "t.ruiz@old-domain.example, ")
        await smime.toggleEncryption()
        await smime.encryption.task?.value
        guard case .problem(_, nil) = smime.encryptionLine else {
            return XCTFail("\(String(describing: smime.encryptionLine))")
        }
    }

    /// Only addresses in Bcc stop an encrypted message: separators and spaces
    /// are no recipients, as in the fields, and text that is no address has
    /// the error it has in every message.
    func testOnlyAddressesInBccHoldTheSendBack() async throws {
        for empty in [";", " ; ,\n; "] {
            let service: FakeMailService = makeService()
            let model: ComposeModel = try await makeDraft(service, bcc: empty)
            await model.toggleEncryption()
            await model.encryption.task?.value
            XCTAssertNil(model.encryptionLine, "\(empty.debugDescription)")
            XCTAssertEqual(model.encryptionLock, .closed)
            _ = await model.send()
            XCTAssertEqual(service.sentDrafts.map(\.encrypt), [true])
            XCTAssertEqual(service.sentDrafts.map(\.bcc), [[]])
        }
        for hidden in ["olga@example.com", "; olga@example.com;", "nobody; Olga <olga@example.com>"] {
            let service: FakeMailService = makeService()
            let model: ComposeModel = try await makeDraft(service, bcc: hidden)
            await model.toggleEncryption()
            _ = await model.send()
            XCTAssertEqual(model.encryptionLine, .problem(text: "Encrypted mail can’t have Bcc.", address: nil), hidden)
            XCTAssertEqual(service.sentDrafts.count, 0)
        }
        let service: FakeMailService = makeService()
        let invalid: ComposeModel = try await makeDraft(service, bcc: "nobody;")
        await invalid.toggleEncryption()
        await invalid.encryption.task?.value
        _ = await invalid.send()
        XCTAssertNil(invalid.encryptionLine)
        XCTAssertEqual(invalid.sendError, "Bcc: not an address: nobody")
        XCTAssertEqual(invalid.invalidEntries(in: .bcc), ["nobody"])
        XCTAssertEqual(service.sentDrafts.count, 0)
    }

    /// A changed key is said but holds nothing back, and gives way to the
    /// missing attachment warning.
    func testANewKeyIsSaid() async throws {
        let service: FakeMailService = makeService()
        service.outgoingEncryptionStore.setKey(
            "anna@petrova.studio", .pgp(fingerprint: "41C7", origin: .senderMail, since: 1_794_441_600, isNew: true))
        let model: ComposeModel = try await makeDraft(service)
        XCTAssertNil(model.encryptionLine, "nothing to say while the lock is open")
        await model.toggleEncryption()
        await model.encryption.task?.value
        XCTAssertEqual(model.bottomEncryptionLine, .newKey(text: "Anna Petrova has a new key."))
        XCTAssertEqual(model.encryptionLock, .closed)
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.count, 1)
    }

    /// A sender without a key while the lock is closed: the lock stays and is blocked.
    func testAnotherSenderWithoutAKeyBlocks() async throws {
        let service: FakeMailService = makeService()
        service.addAccount(id: 2, email: "me@fastmail.example")
        let model: ComposeModel = try await makeDraft(service)
        await model.toggleEncryption()
        model.chooseFrom(accountID: 2, email: "me@fastmail.example")
        await model.encryption.task?.value
        XCTAssertTrue(model.draft.encrypts)
        XCTAssertEqual(model.encryptionLock, .blocked)
        XCTAssertNotNil(model.encryptionLine)
    }

    /// A saved draft keeps its closed lock.
    func testASavedDraftKeepsTheLock() async throws {
        let service: FakeMailService = makeService()
        let model: ComposeModel = try await makeDraft(service)
        await model.toggleEncryption()
        XCTAssertTrue(ComposeDraft(info: model.info()).encrypts)
    }

    /// `⌥⌘E` is the lock's key, in a compose window and a quick reply; `⌘E` is not.
    func testTheShortcut() {
        XCTAssertEqual(ComposeKey.from(keyCode: 14, characters: "e", modifiers: [.command, .option]), .toggleEncryption)
        XCTAssertNil(ComposeKey.from(keyCode: 14, characters: "e", modifiers: [.command]))
        XCTAssertEqual(
            QuickReplyKey.from(keyCode: 14, characters: "e", modifiers: [.command, .option]), .compose(.toggleEncryption))
    }

    // MARK: Answers to encrypted mail

    /// A quick reply over encrypted message 1 from Anna.
    ///
    /// - Returns: The fake, the app and the box.
    private func makeQuickReply() async throws -> (FakeMailService, AppModel, QuickReplyModel) {
        let service: FakeMailService = makeService()
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.setRepliesCarryOriginal(true)
        service.encryptionStore.setOpens(1)
        let app: AppModel = await QuickReplyFixtures.makeModel(service)
        await app.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
        await quick.compose.encryption.task?.value
        return (service, app, quick)
    }

    /// Closing the lock takes the original in, opening it takes it out in
    /// the same step, and the user's words stay.
    func testTheOriginalFollowsTheLock() async throws {
        let (_, _, quick) = try await makeQuickReply()
        quick.setUserText("Agreed.")
        XCTAssertTrue(quick.compose.leavesOutEncryptedOriginal)
        XCTAssertEqual(quick.compose.includeOriginalTitle, "Include unencrypted")
        await quick.toggleEncryption()
        XCTAssertTrue(quick.compose.draft.encrypts)
        XCTAssertTrue(quick.compose.sendsEncryptedOriginal)
        XCTAssertFalse(quick.compose.showsEncryptedOriginalRow)
        XCTAssertEqual(quick.userText, "Agreed.")
        await quick.toggleEncryption()
        XCTAssertFalse(quick.compose.draft.encrypts)
        XCTAssertTrue(quick.compose.leavesOutEncryptedOriginal)
        XCTAssertNil(quick.compose.draft.quoted)
        XCTAssertEqual(quick.userText, "Agreed.")
    }

    /// What came with the original cannot be told any more, as its message
    /// does not open or is gone: the original goes, and the lock opens only
    /// with the next click, after the user could check the rest.
    func testTheLockStaysClosedWhileTheRestIsToBeChecked() async throws {
        for isGone in [false, true] {
            let (service, _, quick) = try await makeQuickReply()
            await quick.toggleEncryption()
            var draft: ComposeDraft = ComposeDraft(info: quick.compose.info())
            if isGone {
                draft.inReplyTo = nil
            } else {
                service.encryptionStore.setOpens(1, false)
            }
            let reopened: ComposeModel = ComposeModel(
                draft: draft, accounts: try service.accounts(), initialFocus: .body, service: service,
                autosaveDelay: .seconds(3600))
            await reopened.encryption.task?.value
            await reopened.toggleEncryption()
            XCTAssertTrue(reopened.draft.encrypts)
            XCTAssertNil(reopened.draft.quoted)
            XCTAssertEqual(reopened.attachmentNotice, "Check the subject and attachments")
            XCTAssertEqual(reopened.leavesOutEncryptedOriginal, !isGone)
            await reopened.toggleEncryption()
            XCTAssertFalse(reopened.draft.encrypts)
            XCTAssertNil(reopened.draft.quoted)
        }
    }

    /// The lock is opened again before the original asked for is read: it
    /// does not go into what is a readable message by then.
    func testOpeningTheLockWhileTheOriginalIsRead() async throws {
        let (_, _, quick) = try await makeQuickReply()
        let model: ComposeModel = quick.compose
        let subject: String = model.draft.subject
        let closing: Task<Void, Never> = Task { await model.toggleEncryption() }
        while !model.draft.encrypts {
            await Task.yield()
        }
        await model.toggleEncryption()
        await closing.value
        XCTAssertFalse(model.draft.encrypts)
        XCTAssertNil(model.draft.quoted)
        XCTAssertEqual(model.draft.subject, subject)
    }

    /// Another mode of the box never opens the lock by itself.
    func testAnotherModeKeepsTheLockClosed() async throws {
        let (_, app, quick) = try await makeQuickReply()
        await quick.toggleEncryption()
        await app.setQuickReplyMode(.forward)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertTrue(quick.compose.draft.encrypts)
    }

    // MARK: Words

    /// What the popover says of each kind of key.
    func testThePopoversWords() throws {
        let now: Date = Date(timeIntervalSince1970: 1_798_700_000)
        let mail: RecipientKeyNote = RecipientKeyNote(Self.annaKey, now: now)
        XCTAssertTrue(mail.origin.hasPrefix("From mail · "))
        XCTAssertEqual(mail.tone, .plain)
        XCTAssertEqual(mail.detail?.hasPrefix("41C7 D0B3 9E15"), true)
        let file: RecipientKeyNote = RecipientKeyNote(
            .pgp(fingerprint: "41C7", origin: .file, since: nil, isNew: false), now: now)
        XCTAssertEqual(file.origin, "From a file")
        let changed: RecipientKeyNote = RecipientKeyNote(
            .pgp(fingerprint: "41C7", origin: .senderMail, since: 1_600_000_000, isNew: true), now: now)
        XCTAssertTrue(changed.origin.hasPrefix("New key · "))
        XCTAssertTrue(changed.origin.contains("2020"), "another year is written")
        XCTAssertEqual(changed.tone, .changed)
        let certificate: RecipientKeyNote = RecipientKeyNote(
            .smime(issuer: "Sectigo", validUntil: 1_804_075_200, since: nil), now: now)
        XCTAssertEqual(certificate.detail?.hasPrefix("Sectigo · until "), true)
        let words: [RecipientKeyProblem: String] = [
            .noKey: "No key", .expired: "Expired", .unusable: "Can’t be used", .notTrusted: "Not trusted",
        ]
        for (problem, expected) in words {
            let note: RecipientKeyNote = RecipientKeyNote(.missing(problem: problem), now: now)
            XCTAssertEqual(note.origin, expected)
            XCTAssertEqual(note.tone, .missing)
            XCTAssertNil(note.detail)
        }
    }

    /// The Outbox's words for a message that could not be encrypted.
    func testTheOutboxSaysWhyAMessageWasNotEncrypted() {
        let now: Int64 = 1_700_000_000
        let entry: OutboxEntry = OutboxEntry(
            id: 1, accountId: 1, fromAddress: "gleb@work.example", subject: "Offer",
            recipients: ["t.ruiz@old-domain.example"], status: .failed,
            error: "Could not encrypt: Tomás Ruiz’s key has expired", attempts: 1, queuedAt: now - 120,
            notBefore: now - 115, lastAttempt: now - 110)
        let phase: OutboxPhase = OutboxPresentation.phase(
            entry, now: now, offline: false, passRunning: false, host: "smtp.work.example")
        XCTAssertEqual(phase, .unencrypted(reason: "Tomás Ruiz’s key has expired"))
        XCTAssertEqual(OutboxPresentation.snippet(phase), "Not sent · could not encrypt")
        XCTAssertEqual(OutboxPresentation.tone(phase), .danger)
        XCTAssertEqual(
            OutboxPresentation.strip(phase),
            SendStatusStripState(
                kind: .failed, text: "Not sent · Tomás Ruiz’s key has expired", links: [.retry, .edit, .cancel]))
        XCTAssertEqual(OutgoingRowStatus.of(entry, phase: phase, now: TimeInterval(now)), .failed)
        XCTAssertTrue(RowMenu.outgoingHasMenu(phase))
        XCTAssertTrue(OutboxPresentation.lacksCredentials(entry.error))
        XCTAssertFalse(OutboxPresentation.lacksCredentials("Mailbox unavailable"))
        XCTAssertFalse(OutboxPresentation.lacksCredentials(nil))
    }
}
