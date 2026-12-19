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
            ["Off", "With S/MIME certificate", "With PGP key"])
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
            model.generalMenuRows(menu).map(\.title), ["Off", "With S/MIME certificate", "With PGP key"])
        XCTAssertEqual(model.generalMenuRows(menu).map(\.isCurrent), [false, true, false])

        // The stored choice is read again at launch.
        await model.reloadEncryption()
        XCTAssertEqual(model.encryption.signing[1], .smime)

        await model.setSignOutgoing(for: 1, nil)
        XCTAssertNil(model.encryption.signing[1])
        XCTAssertNil(try service.signOutgoing(accountID: 1))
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
}
