import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Signing outgoing mail (Figma "48 · Signing outgoing mail"): the
/// account's "Sign outgoing mail" pop-up, the signed mark of a draft, and
/// the Outbox's words for a message that could not be signed; over the
/// fake core.
@MainActor
final class OutgoingSigningTests: XCTestCase {
    /// A temporary data directory, removed after each test.
    private var directory: URL!

    /// Create the temporary directory.
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-sign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Remove the temporary directory.
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// A model over a fake with Work (which has an S/MIME certificate) and Personal.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.outgoingSigningStore.allow("gleb@work.example", .smime)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openSettings: {}),
            pgpKeys: PgpKeyStore.files(dataDirectory: directory)
        )
        await model.loadInitialState()
        await model.prepareEncryption()
        return (service, model)
    }

    /// A draft from an account over the fake.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - accountID: The sending account.
    /// - Returns: The draft, its first question to the core answered.
    private func makeDraft(_ service: FakeMailService, accountID: Int64 = 1) async throws -> ComposeModel {
        let draft: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: accountID, to: "anna@example.com", subject: "Plan"),
            accounts: try service.accounts(), initialFocus: .body, service: service, autosaveDelay: .seconds(3600))
        await draft.signingTask?.value
        return draft
    }

    /// The menu's words, top first, and every way has a title.
    func testChoicesAndTitles() {
        XCTAssertEqual(OutgoingSigningText.row, "Sign outgoing mail")
        XCTAssertEqual(
            OutgoingSigningText.choices.map(OutgoingSigningText.title),
            ["Off", "With PGP key", "With S/MIME certificate"])
    }

    /// The pop-up starts at Off, lists the three choices with the current
    /// one checked, and a choice is stored for that account only.
    func testThePopUpStoresTheAccountsChoice() async throws {
        let (service, model) = await makeApp()
        let menu: GeneralMenu = .signOutgoing(accountID: 1)
        XCTAssertEqual(menu.accessibilityName, "Sign outgoing mail")
        XCTAssertNil(model.encryption.signing[1])
        XCTAssertEqual(model.generalMenuRows(menu).map(\.isCurrent), [true, false, false])

        await model.setSignOutgoing(for: 1, .smime)
        XCTAssertEqual(model.encryption.signing[1], .smime)
        XCTAssertNil(model.encryption.signing[2])
        XCTAssertEqual(try service.signOutgoing(accountID: 1), .smime)
        XCTAssertNil(try service.signOutgoing(accountID: 2))
        XCTAssertEqual(
            model.generalMenuRows(menu).map(\.title), ["Off", "With PGP key", "With S/MIME certificate"])
        XCTAssertEqual(model.generalMenuRows(menu).map(\.isCurrent), [false, false, true])

        // The stored choice is read again at launch.
        await model.reloadEncryption()
        XCTAssertEqual(model.encryption.signing[1], .smime)

        await model.setSignOutgoing(for: 1, nil)
        XCTAssertNil(model.encryption.signing[1])
        XCTAssertNil(try service.signOutgoing(accountID: 1))
    }

    /// Choosing a row of the open menu stores the way that row names.
    func testChoosingARowStoresTheWayItNames() async throws {
        let (service, model) = await makeApp()
        let ways: [String: OutgoingSigning?] = [
            "Off": nil, "With PGP key": .pgp, "With S/MIME certificate": .smime,
        ]
        let menu: GeneralMenu = .signOutgoing(accountID: 1)
        let titles: [String] = model.generalMenuRows(menu).map(\.title)
        XCTAssertEqual(Set(titles), Set(ways.keys))
        // Off last, so that each choice changes what is stored.
        for index in titles.indices.reversed() {
            let way: OutgoingSigning? = try XCTUnwrap(ways[titles[index]])
            model.toggleGeneralMenu(menu)
            model.chooseGeneralMenuRow(index)
            for _ in 0..<200 where model.encryption.signing[1] != way {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(model.encryption.signing[1], way, titles[index])
            XCTAssertEqual(try service.signOutgoing(accountID: 1), way, titles[index])
        }
    }

    /// A choice that cannot be stored changes nothing and says so.
    func testAChoiceThatCannotBeStoredIsNotShown() async {
        let (service, model) = await makeApp()
        service.outgoingSigningStore.fail(with: .Storage(message: "disk full"))
        await model.setSignOutgoing(for: 1, .pgp)
        XCTAssertNil(model.encryption.signing[1])
        XCTAssertEqual(model.notice, "Could not save the setting")
    }

    /// A draft has the mark only when its account signs and its From
    /// address has a certificate or key of that kind; it follows the From address.
    func testTheMarkFollowsTheAccountAndTheFromAddress() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        service.outgoingSigningStore.allow("gleb@work.example", .smime)

        // Signing is off: no mark.
        var draft: ComposeModel = try await makeDraft(service)
        XCTAssertNil(draft.signing)

        try service.setSignOutgoing(accountID: 1, signing: .smime)
        try service.setSignOutgoing(accountID: 2, signing: .smime)
        draft = try await makeDraft(service)
        XCTAssertEqual(draft.signing, .smime)

        // Personal signs too but has no certificate: its mail goes unsigned.
        draft.chooseFrom(accountID: 2, email: "gleb@fastmail.example")
        XCTAssertNil(draft.signing, "the mark goes at once, before the core answers")
        await draft.signingTask?.value
        XCTAssertNil(draft.signing)

        draft.chooseFrom(accountID: 1, email: "gleb@work.example")
        await draft.signingTask?.value
        XCTAssertEqual(draft.signing, .smime)

        // Another address of Work without a certificate of its own.
        _ = try service.addSenderAddress(accountId: 1, email: "sales@work.example", displayName: "Sales")
        draft.chooseFrom(accountID: 1, email: "sales@work.example")
        await draft.signingTask?.value
        XCTAssertNil(draft.signing)
    }

    /// Changing the account's choice in Settings updates an open draft.
    func testAnOpenDraftFollowsTheSetting() async throws {
        let (_, model) = await makeApp()
        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        let draft: ComposeModel = model.makeComposeModel(ComposeDraft.new(from: account), focus: .body)
        model.compose.track(draft)
        await draft.signingTask?.value
        XCTAssertNil(draft.signing)

        await model.setSignOutgoing(for: 1, .smime)
        await draft.signingTask?.value
        XCTAssertEqual(draft.signing, .smime)

        await model.setSignOutgoing(for: 1, nil)
        await draft.signingTask?.value
        XCTAssertNil(draft.signing)
    }

    /// A message that could not be signed: the row says so without
    /// counting tries, the strip gives the reason, and it can be retried.
    func testTheOutboxSaysWhyAMessageWasNotSigned() {
        let now: Int64 = 1_700_000_000
        let entry: OutboxEntry = OutboxEntry(
            id: 1, accountId: 1, fromAddress: "gleb@work.example", subject: "Re: Q1 roadmap draft",
            recipients: ["t.ruiz@old-domain.example"], status: .failed,
            error: "Could not sign: S/MIME certificate expired", attempts: 1, queuedAt: now - 120,
            notBefore: now - 115, lastAttempt: now - 110)
        let phase: OutboxPhase = OutboxPresentation.phase(entry, now: now, offline: false, passRunning: false, host: "smtp.work.example")
        XCTAssertEqual(phase, .unsigned(reason: "S/MIME certificate expired"))
        XCTAssertEqual(OutboxPresentation.snippet(phase), "Not sent · could not sign")
        XCTAssertEqual(OutboxPresentation.tone(phase), .danger)
        XCTAssertEqual(
            OutboxPresentation.strip(phase),
            SendStatusStripState(kind: .failed, text: "Not sent · S/MIME certificate expired", links: [.retry, .edit, .cancel]))
        XCTAssertEqual(OutgoingRowStatus.of(entry, phase: phase, now: TimeInterval(now)), .failed)
        XCTAssertTrue(RowMenu.outgoingHasMenu(phase))

        XCTAssertEqual(OutboxPresentation.couldNotSignReason("Could not sign: PGP key missing"), "PGP key missing")
        XCTAssertNil(OutboxPresentation.couldNotSignReason("Code: 550, Message: Mailbox unavailable"))
        XCTAssertNil(OutboxPresentation.couldNotSignReason("login failed: could not sign in"))
    }

    // MARK: Failed lookups, open drafts and Undo of Cancel

    /// An app over a fake and a key store.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - store: Where PGP keys are kept.
    /// - Returns: The model, its keys and certificates read.
    private func makeApp(_ service: FakeMailService, pgpKeys store: PgpKeyStore) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openSettings: {}),
            pgpKeys: store
        )
        await model.loadInitialState()
        await model.prepareEncryption()
        return model
    }

    /// A lookup that found nothing is "no such item"; any other failure
    /// (a locked Keychain, access refused) is an error, not "no key".
    func testAKeychainFailureIsNotTakenForAMissingItem() throws {
        XCTAssertNil(try SystemKeychain.password(status: errSecItemNotFound, item: nil))
        XCTAssertEqual(try SystemKeychain.password(status: errSecSuccess, item: Data("key".utf8) as CFData), "key")
        for status: OSStatus in [errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled, errSecNotAvailable] {
            XCTAssertThrowsError(try SystemKeychain.password(status: status, item: nil)) { error in
                XCTAssertEqual(error as? SystemKeychain.ReadError, SystemKeychain.ReadError(status: status))
            }
        }
        XCTAssertThrowsError(try SystemKeychain.password(status: errSecSuccess, item: nil))
    }

    /// A key file that is there and cannot be read is an error, not "no key".
    func testAKeyFileThatCannotBeReadIsNotTakenForNoKey() throws {
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        try store.store(Data([1, 2, 3]), for: "gleb@work.example")
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        let name: String = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: folder.path).first)
        let file: URL = folder.appendingPathComponent(name)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        XCTAssertThrowsError(try store.key(for: "gleb@work.example"))
        XCTAssertNil(try store.key(for: "gleb@fastmail.example"), "an account without a file has no key")
    }

    /// At launch the app tells the core whether every key store was read:
    /// one that failed is reported, so "no key" is not taken for settled.
    func testAFailedKeyReadIsReportedToTheCore() async {
        struct Denied: Error {}
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        let denied: PgpKeyStore = PgpKeyStore(
            readsKeychainCertificates: true,
            reader: { email in
                if email == "gleb@fastmail.example" { throw Denied() }
                return nil
            }, writer: { _, _ in }, remover: { _ in })
        _ = await makeApp(service, pgpKeys: denied)
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports, [false])
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 1)
        XCTAssertEqual(service.outgoingSigningStore.noKeychainIdentitiesCount, 0)
    }

    /// A read that worked is reported as complete; a run that leaves the
    /// Keychain alone says it has no certificates, for certain.
    func testACompleteReadIsReportedToTheCore() async {
        let (service, _) = await makeApp()
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports, [true])
        XCTAssertEqual(service.outgoingSigningStore.noKeychainIdentitiesCount, 1)
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 0)
    }

    /// A quick reply over a draft, as one being written in a reader.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - threadID: Its conversation.
    /// - Returns: The quick reply.
    private func quickReply(in model: AppModel, threadID: Int64) throws -> QuickReplyModel {
        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        return QuickReplyModel(
            compose: model.makeComposeModel(ComposeDraft.new(from: account), focus: .body), threadID: threadID,
            mode: .reply, targetID: 1, newestID: 1, original: "", userText: "", isOpen: true)
    }

    /// Every open draft follows the setting: a compose window and the
    /// quick replies of the mailbox tab, a mail tab and each message window.
    func testEveryKindOfOpenDraftFollowsTheSetting() async throws {
        let (service, model) = await makeApp()
        service.addMessages([1, 2, 3, 4], to: 10)
        await model.select(.mailbox(id: 10))
        await model.openInNewTab(1)
        await model.openInWindow(2)
        await model.openInWindow(3)
        let tab: MailTab = try XCTUnwrap(model.tabs.tabs.first)
        XCTAssertEqual(model.messageWindows.windows.count, 2)

        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        let window: ComposeModel = model.makeComposeModel(ComposeDraft.new(from: account), focus: .body)
        model.compose.track(window)
        model.reader.quickReply = try quickReply(in: model, threadID: 100)
        tab.reader.quickReply = try quickReply(in: model, threadID: 101)
        for (index, messageWindow) in model.messageWindows.windows.enumerated() {
            messageWindow.reader.quickReply = try quickReply(in: model, threadID: 102 + Int64(index))
        }
        let drafts: [ComposeModel] =
            [window] + ([model.reader, tab.reader] + model.messageWindows.windows.map(\.reader)).compactMap { $0.quickReply?.compose }
        XCTAssertEqual(drafts.count, 5)
        for draft in drafts {
            await draft.signingTask?.value
            XCTAssertNil(draft.signing)
        }

        await model.setSignOutgoing(for: 1, .smime)
        for (index, draft) in drafts.enumerated() {
            await draft.signingTask?.value
            XCTAssertEqual(draft.signing, .smime, "draft \(index)")
        }

        await model.setSignOutgoing(for: 1, nil)
        for (index, draft) in drafts.enumerated() {
            await draft.signingTask?.value
            XCTAssertNil(draft.signing, "draft \(index)")
        }
    }

    /// A new default address reaches an open draft: its From line and its
    /// mark are about the address the store will send from.
    func testAnOpenDraftFollowsTheDefaultSenderAndARemovedAlias() async throws {
        let (service, model) = await makeApp()
        _ = try service.addSenderAddress(accountId: 1, email: "sales@work.example", displayName: "Sales")
        await model.sidebar.load()
        await model.setSignOutgoing(for: 1, .smime)
        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        let draft: ComposeModel = model.makeComposeModel(ComposeDraft.new(from: account), focus: .body)
        model.compose.track(draft)
        await draft.signingTask?.value
        XCTAssertEqual(draft.currentFrom?.email, "gleb@work.example")
        XCTAssertEqual(draft.signing, .smime)

        // The alias, which has no certificate, becomes the default.
        await model.makeDefaultSender("sales@work.example", account: 1)
        await draft.signingTask?.value
        XCTAssertEqual(draft.currentFrom?.email, "sales@work.example", "the From line shows what will be sent from")
        XCTAssertNil(draft.signing, "and the mark is about that address")

        // The draft chooses the alias; the alias is removed: back to the default.
        await model.makeDefaultSender("gleb@work.example", account: 1)
        draft.chooseFrom(accountID: 1, email: "sales@work.example")
        await draft.signingTask?.value
        XCTAssertNil(draft.signing)
        await model.removeSenderAddress("sales@work.example", account: 1)
        await draft.signingTask?.value
        XCTAssertEqual(draft.currentFrom?.email, "gleb@work.example")
        XCTAssertEqual(draft.signing, .smime)
    }

    /// The Accounts settings and Retry of a message that could not be
    /// signed read the Keychain's certificates again: one replaced since
    /// launch is used without a restart.
    func testCertificatesAreReadAgainForSettingsAndForRetry() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let anna: Person = Person(name: "Anna", email: "anna@example.com")
        service.addOutboxEntry(
            id: 31, accountID: 1, subject: "Unsigned", to: [anna], status: .failed,
            error: "Could not sign: S/MIME certificate expired")
        service.addOutboxEntry(id: 32, accountID: 1, subject: "Refused", to: [anna], status: .failed, error: "550 no")
        let keychain: PgpKeyStore = PgpKeyStore(
            readsKeychainCertificates: true, reader: { _ in nil }, writer: { _, _ in }, remover: { _ in })
        let model: AppModel = await makeApp(service, pgpKeys: keychain)
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 1, "at launch")
        XCTAssertNil(model.encryption.certificates[1])

        // A certificate arrives in the Keychain; the Encryption block comes on screen.
        service.encryptionStore.addCertificate(
            OwnSmimeCertificate(issuer: "Sectigo", notAfter: 1_804_075_200), for: "gleb@work.example")
        await model.encryptionSettingsShown()
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 2)
        XCTAssertEqual(model.encryption.certificates[1]?.issuer, "Sectigo")

        // Retry of the message that could not be signed reads them again first.
        await model.outbox.refresh()
        await model.retryOutgoing(31)
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 3)
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports, [true, true])
        // Any other failure does not touch the Keychain.
        await model.retryOutgoing(32)
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 3)
    }

    /// Undo of Cancel queues the message through the call that keeps what
    /// it was to be signed with, not through the ordinary send.
    func testUndoOfCancelKeepsTheSigningRequirement() async throws {
        let (service, model) = await makeApp()
        let anna: Person = Person(name: "Anna", email: "anna@example.com")
        service.addOutboxEntry(id: 31, accountID: 1, subject: "Waiting", to: [anna])
        service.addOutboxEntry(
            id: 32, accountID: 1, subject: "Unsigned", to: [anna], status: .failed,
            error: "Could not sign: PGP key missing")
        await model.outbox.refresh()

        for (id, subject) in [(Int64(31), "Waiting"), (Int64(32), "Unsigned")] {
            await model.cancelOutgoing(id)
            let draftID: Int64 = try XCTUnwrap(try service.drafts().first { $0.subject == subject }?.id)
            XCTAssertEqual(model.undo.offer?.label, "Moved to Drafts")
            await model.undoFromBar()
            XCTAssertEqual(service.outgoingSigningStore.cancelledDraftsSentAgain.last, draftID, subject)
            XCTAssertTrue(model.outbox.entries.contains { $0.subject == subject })
        }
        XCTAssertEqual(service.outgoingSigningStore.cancelledDraftsSentAgain.count, 2)
    }

    // MARK: Certificates in Settings and unreadable stored keys

    /// The Encryption block reads the certificates again every time it
    /// comes on screen, whatever is shown already: a certificate that was
    /// replaced, and a first certificate for an account that has a PGP key.
    func testTheEncryptionBlockAlwaysReadsCertificatesAgain() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        service.encryptionStore.addCertificate(
            OwnSmimeCertificate(issuer: "Sectigo", notAfter: 1_804_075_200), for: "gleb@work.example")
        let stored: Data = Data("key:9A3F62C17B0ED455:gleb@fastmail.example".utf8)
        let keychain: PgpKeyStore = PgpKeyStore(
            readsKeychainCertificates: true,
            reader: { email in email == "gleb@fastmail.example" ? stored : nil }, writer: { _, _ in }, remover: { _ in })
        let model: AppModel = await makeApp(service, pgpKeys: keychain)
        XCTAssertEqual(model.encryption.certificates[1]?.issuer, "Sectigo")
        XCTAssertNotNil(model.encryption.keys[2])
        XCTAssertNil(model.encryption.certificates[2])
        let reads: Int = service.encryptionStore.keychainReadCount

        // Work's certificate is replaced; Personal, which has a PGP key, gets its first.
        service.encryptionStore.addCertificate(
            OwnSmimeCertificate(issuer: "Actalis", notAfter: 1_900_000_000), for: "gleb@work.example")
        service.encryptionStore.addCertificate(
            OwnSmimeCertificate(issuer: "Actalis", notAfter: 1_900_000_000), for: "gleb@fastmail.example")
        await model.encryptionSettingsShown()
        XCTAssertEqual(service.encryptionStore.keychainReadCount, reads + 1)
        XCTAssertEqual(model.encryption.certificates[1]?.issuer, "Actalis")
        XCTAssertEqual(model.encryption.certificates[2]?.issuer, "Actalis")
    }

    /// Stored bytes the core cannot take as a key are a failed read, not
    /// "this account has no key": the keys go over with the outcome in one call.
    func testStoredBytesThatAreNotAKeyAreReportedAsAnIncompleteRead() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        try store.store(Data("key:9A3F62C17B0ED455:gleb@work.example".utf8), for: "gleb@work.example")
        try store.store(Data("damaged".utf8), for: "gleb@fastmail.example")
        let model: AppModel = await makeApp(service, pgpKeys: store)
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports, [false])
        XCTAssertNotNil(model.encryption.keys[1], "the key that could be read is there")
        XCTAssertNil(model.encryption.keys[2])
    }

    // MARK: A key reread during an import or removal

    /// While the keys are read again (Retry), a key is imported for an
    /// account the batch has already read, and removed for another. The
    /// batch, read before the changes, does not replace them: the core
    /// ends with the imported key, and the removed key stays gone.
    func testAKeyRereadInProgressDoesNotOverwriteANewerImportOrRemoval() async throws {
        let work: String = "gleb@work.example"
        let personal: String = "gleb@fastmail.example"
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: work, displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: personal, displayName: "Gleb Vodovozov")
        service.addAccount(id: 3, email: "gleb@last.example", displayName: "Gleb Vodovozov")
        let keys: PausingKeys = PausingKeys(pausesAt: "gleb@last.example")
        // Personal has a key from the start; Work has none.
        keys.put(Data("key:0000000000000001:\(personal)".utf8), for: personal)
        let model: AppModel = await makeApp(service, pgpKeys: keys.store)
        XCTAssertNil(service.pgpSecret(for: work))
        XCTAssertNotNil(service.pgpSecret(for: personal))

        // Retry reads Work (no key) and Personal (its key), then waits at the last account.
        keys.pause()
        let reread: Task<Void, Never> = Task { await model.rereadCredentials() }
        await keys.waitUntilPaused()
        // Meanwhile a key is imported for Work and Personal's is removed.
        let imported: Task<Void, Never> = Task {
            await model.importPgpKey(bytes: Data("key:9A3F62C17B0ED455".utf8), passphrase: nil, for: 1)
        }
        model.askToRemovePgpKey(for: 2)
        let removed: Task<Void, Never> = Task { await model.removePgpKey() }
        try await Task.sleep(for: .milliseconds(300))
        keys.resume()
        await reread.value
        await imported.value
        await removed.value

        XCTAssertNotNil(service.pgpSecret(for: work), "the imported key is what the core holds")
        XCTAssertNotNil(model.encryption.keys[1])
        XCTAssertNil(service.pgpSecret(for: personal), "the removed key stays gone")
        XCTAssertNil(model.encryption.keys[2])
        XCTAssertNotNil(keys.key(for: work))
        XCTAssertNil(keys.key(for: personal))
    }

    // MARK: The key store of an added account

    /// An account added while the app runs has its key store read at
    /// once: a key kept there from before reaches the core without Retry,
    /// with the new account among those that were read.
    func testAnAddedAccountHasItsStoredKeyLoaded() async throws {
        let added: String = "gleb@fastmail.example"
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        try store.store(Data("key:9A3F62C17B0ED455:\(added)".utf8), for: added)
        let model: AppModel = await makeApp(service, pgpKeys: store)
        XCTAssertEqual(service.outgoingSigningStore.pgpAccountsReadReports, [[1]])
        XCTAssertNil(service.pgpSecret(for: added))

        service.addAccount(id: 2, email: added, displayName: "Gleb Vodovozov")
        await model.accountAdded(2, fixed: false)

        XCTAssertEqual(service.outgoingSigningStore.pgpAccountsReadReports.last, [1, 2])
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports.last, true)
        XCTAssertNotNil(service.pgpSecret(for: added), "the core holds the key without Retry")
        XCTAssertEqual(model.encryption.keys[2]?.keyId, "9A3F62C17B0ED455")
    }

    /// When the added account's key store cannot be read, the core is not
    /// told that the account was read, so it does not take it to have no key.
    func testAnAddedAccountWithAnUnreadableKeyStoreIsNotReportedAsRead() async {
        struct Denied: Error {}
        let added: String = "gleb@fastmail.example"
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        let denied: PgpKeyStore = PgpKeyStore(
            readsKeychainCertificates: false,
            reader: { email in
                if email == added { throw Denied() }
                return nil
            }, writer: { _, _ in }, remover: { _ in })
        let model: AppModel = await makeApp(service, pgpKeys: denied)
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports, [true])

        service.addAccount(id: 2, email: added, displayName: "Gleb Vodovozov")
        await model.accountAdded(2, fixed: false)

        XCTAssertEqual(service.outgoingSigningStore.pgpAccountsReadReports.last, [1])
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports.last, false, "the lookup is not complete")
    }

    // MARK: A delayed key reread

    /// A Retry that starts before an account is added and gets to read
    /// the keys only afterwards works from the accounts there are then:
    /// the new account's stored key is loaded, not dropped.
    func testADelayedRetryKeepsTheKeyOfAnAccountAddedMeanwhile() async throws {
        let added: String = "gleb@fastmail.example"
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        try store.store(Data("key:9A3F62C17B0ED455:\(added)".utf8), for: added)
        let model: AppModel = await makeApp(service, pgpKeys: store)

        // Something else holds the key store, so Retry waits before it reads anything.
        let held: DispatchSemaphore = DispatchSemaphore(value: 0)
        let release: DispatchSemaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            store.withKeysUnchanged {
                held.signal()
                release.wait()
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                held.wait()
                continuation.resume()
            }
        }
        let retry: Task<Void, Never> = Task { await model.rereadCredentials() }
        try await Task.sleep(for: .milliseconds(200))
        // The account is added while Retry waits; its own reread waits behind it.
        service.addAccount(id: 2, email: added, displayName: "Gleb Vodovozov")
        let adding: Task<Void, Never> = Task { await model.accountAdded(2, fixed: false) }
        try await Task.sleep(for: .milliseconds(200))
        release.signal()
        await retry.value
        await adding.value

        XCTAssertNotNil(service.pgpSecret(for: added), "the key is still in the core")
        XCTAssertEqual(model.encryption.keys[2]?.keyId, "9A3F62C17B0ED455")
        for report in service.outgoingSigningStore.pgpAccountsReadReports.dropFirst() {
            XCTAssertEqual(report, [1, 2], "no handover after the account was added leaves it out")
        }
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports.last, true)
    }

    // MARK: Accounts that differ only in case

    /// Two accounts whose addresses differ only in the case of a letter
    /// outside ASCII are handed over apart, by id: each with its own key,
    /// and a store that could not be read leaves out only its account.
    func testAccountsThatDifferInCaseAreHandedOverApart() async {
        struct Denied: Error {}
        let lower: String = "rémi@domain.test"
        let upper: String = "Rémi@domain.test"
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: lower, displayName: "Rémi")
        service.addAccount(id: 2, email: upper, displayName: "Rémi")
        let denied: Toggle = Toggle(true)
        let store: PgpKeyStore = PgpKeyStore(
            readsKeychainCertificates: false,
            reader: { email in
                if email == upper {
                    if denied.isOn { throw Denied() }
                    return Data("key:BBBBBBBBBBBBBBBB:\(upper)".utf8)
                }
                return email == lower ? Data("key:AAAAAAAAAAAAAAAA:\(lower)".utf8) : nil
            }, writer: { _, _ in }, remover: { _ in })
        let model: AppModel = await makeApp(service, pgpKeys: store)

        // The second account's store failed: it is not among those read,
        // and the first account's key is not taken for its key.
        XCTAssertEqual(service.outgoingSigningStore.pgpAccountsReadReports, [[1]])
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports, [false])
        XCTAssertEqual(service.pgpKeyInfo(accountID: 1)?.keyId, "AAAAAAAAAAAAAAAA")
        XCTAssertNil(service.pgpKeyInfo(accountID: 2))
        XCTAssertEqual(model.encryption.keys[1]?.keyId, "AAAAAAAAAAAAAAAA")
        XCTAssertNil(model.encryption.keys[2])

        // Read again once the store answers: each account has its own key.
        denied.set(false)
        await model.rereadCredentials()
        XCTAssertEqual(service.outgoingSigningStore.pgpAccountsReadReports.last, [1, 2])
        XCTAssertEqual(service.outgoingSigningStore.pgpKeysReadReports.last, true)
        XCTAssertEqual(service.pgpKeyInfo(accountID: 1)?.keyId, "AAAAAAAAAAAAAAAA")
        XCTAssertEqual(service.pgpKeyInfo(accountID: 2)?.keyId, "BBBBBBBBBBBBBBBB")
        XCTAssertEqual(model.encryption.keys[2]?.keyId, "BBBBBBBBBBBBBBBB")
    }
}

/// A key store in memory whose reads of one address can be made to wait:
/// a reread of every account's key stops there until it is let go.
private final class PausingKeys: @unchecked Sendable {
    /// Guards the fields.
    private let lock: NSLock = NSLock()
    /// The stored keys by address.
    private var stored: [String: Data] = [:]
    /// The address whose read waits.
    private let address: String
    /// Whether reads of the address wait now.
    private var pausing: Bool = false
    /// Whether a read is waiting.
    private var waiting: Bool = false
    /// Lets the waiting read go.
    private let gate: DispatchSemaphore = DispatchSemaphore(value: 0)

    /// Create the store.
    ///
    /// - Parameter address: The address whose read can be made to wait.
    init(pausesAt address: String) {
        self.address = address
    }

    /// The store the app is given.
    var store: PgpKeyStore {
        PgpKeyStore(
            readsKeychainCertificates: false,
            reader: { [self] email in read(email) },
            writer: { [self] email, key in put(key, for: email) },
            remover: { [self] email in lock.withLock { stored[email] = nil } })
    }

    /// Store a key.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - email: The address.
    func put(_ key: Data, for email: String) {
        lock.withLock { stored[email] = key }
    }

    /// The stored key of an address, without waiting.
    ///
    /// - Parameter email: The address.
    /// - Returns: The key, or `nil`.
    func key(for email: String) -> Data? {
        lock.withLock { stored[email] }
    }

    /// Make the next read of the address wait.
    func pause() {
        lock.withLock { pausing = true }
    }

    /// Let the waiting read go; later reads do not wait.
    func resume() {
        lock.withLock { pausing = false }
        gate.signal()
    }

    /// Wait until a read is waiting.
    func waitUntilPaused() async {
        for _ in 0..<500 where !lock.withLock({ waiting }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Read a key as the app does, waiting at the address when asked to.
    ///
    /// - Parameter email: The address.
    /// - Returns: The key, or `nil`.
    private func read(_ email: String) -> Data? {
        let waits: Bool = lock.withLock {
            guard email == address, pausing else { return false }
            waiting = true
            return true
        }
        if waits {
            gate.wait()
        }
        return lock.withLock { stored[email] }
    }
}

/// A yes or no that a test changes while closures on other threads read it.
final class Toggle: @unchecked Sendable {
    /// Guards the value.
    private let lock: NSLock = NSLock()
    /// The value.
    private var value: Bool

    /// Start with a value.
    ///
    /// - Parameter value: The first value.
    init(_ value: Bool) {
        self.value = value
    }

    /// The value now.
    var isOn: Bool {
        lock.withLock { value }
    }

    /// Change the value.
    ///
    /// - Parameter value: The new value.
    func set(_ value: Bool) {
        lock.withLock { self.value = value }
    }
}
