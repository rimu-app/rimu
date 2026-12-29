import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Onboarding, the command palette, live updates and quitting, over the fake
/// service (no network, no real Keychain, no real data directory).
@MainActor
final class OnboardingPaletteLiveTests: XCTestCase {
    /// A Keychain stand-in: records writes (in the fake's call log) and can fail.
    final class FakeKeychain: @unchecked Sendable {
        /// Guards the state.
        private let lock: NSLock = NSLock()
        /// Stored secrets by account.
        private var stored: [String: String] = [:]
        /// The error to throw on write, if any.
        var failure: Error?
        /// Where write steps are logged.
        weak var log: FakeMailService?

        /// Write a password.
        ///
        /// - Parameters:
        ///   - service: The service attribute.
        ///   - account: The account attribute.
        ///   - password: The password.
        /// - Throws: `failure` when set.
        func write(service: String, account: String, password: String) throws {
            log?.note("keychain")
            lock.lock()
            defer { lock.unlock() }
            if let failure {
                throw failure
            }
            stored[account] = password
        }

        /// Read a password.
        ///
        /// - Parameters:
        ///   - service: The service attribute.
        ///   - account: The account attribute.
        /// - Returns: The password, if stored.
        func read(service: String, account: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return stored[account]
        }
    }

    /// A Keychain failure for tests.
    struct KeychainFailure: LocalizedError {
        /// The description.
        var errorDescription: String? { "The Keychain is locked." }
    }

    /// A fake core with no accounts, a fake Keychain and a model over them.
    ///
    /// - Returns: The service, keychain and model (initial state loaded).
    private func makeEmptyApp() async -> (FakeMailService, FakeKeychain, AppModel) {
        let service: FakeMailService = FakeMailService()
        let keychain: FakeKeychain = FakeKeychain()
        keychain.log = service
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let model: AppModel = AppModel(service: service, secrets: secrets, searchDebounce: .zero)
        await model.loadInitialState()
        return (service, keychain, model)
    }

    // MARK: Onboarding

    /// Servers follow the address until edited; Gmail's are filled in at once.
    func testServerGuessAndEditing() async throws {
        let (_, _, model) = await makeEmptyApp()
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        XCTAssertTrue(model.wantsOnboardingWindow)
        XCTAssertEqual(onboarding.step, .welcome)

        onboarding.choose(.gmail)
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        XCTAssertEqual(onboarding.imapHost, "imap.gmail.com")
        XCTAssertTrue(onboarding.subtitle.contains("app password"))

        onboarding.setEmail("gleb@example.org")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        XCTAssertEqual(onboarding.imapHost, "imap.example.org")
        XCTAssertFalse(onboarding.serversEdited)

        onboarding.smtpHost = "mail.example.org"
        XCTAssertTrue(onboarding.serversEdited)
        onboarding.setEmail("gleb@other.org")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        XCTAssertEqual(onboarding.smtpHost, "mail.example.org", "edited servers are kept")
    }

    /// Success runs check → keychain → addAccount → sync → push, and keeps no password.
    func testSuccessOrderAndNoPasswordKept() async throws {
        let (service, keychain, model) = await makeEmptyApp()
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.name = "Gleb"
        onboarding.setEmail("gleb@example.org")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "s3cret-pass"
        XCTAssertNil(onboarding.connectBlocker)

        let id: Int64? = await onboarding.connect()

        XCTAssertNotNil(id)
        XCTAssertEqual(onboarding.password, "", "the password is not kept after success")
        let steps: [String] = service.calls.filter { ["checkLogin", "keychain", "addAccount", "startPush", "sync"].contains($0) }
        XCTAssertEqual(steps, ["checkLogin", "keychain", "addAccount", "startPush", "sync"])
        XCTAssertEqual(keychain.read(service: SecretStore.keychainService, account: "gleb@example.org"), "s3cret-pass")
        XCTAssertEqual(model.firstSync?.isDone, true)
        XCTAssertEqual(model.sidebar.accounts.map(\.email), ["gleb@example.org"])
        XCTAssertEqual(service.pushing, [try XCTUnwrap(id)])
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A refused login and an unreachable server are told apart; nothing is stored or added.
    func testCheckFailureKinds() async throws {
        let (service, keychain, model) = await makeEmptyApp()
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.setEmail("gleb@example.org")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value

        service.failLogin(with: RimuError.Login(message: "AUTHENTICATIONFAILED"))
        onboarding.password = "wrong"
        await onboarding.connect()
        XCTAssertEqual(onboarding.phase, .failed(.login("AUTHENTICATIONFAILED")))
        XCTAssertFalse(OnboardingError.login("x").text.contains("wrong"), "the message never contains the password")
        XCTAssertEqual(onboarding.password, "", "the password is not kept after a failure")

        service.failLogin(with: RimuError.Network(message: "connection refused"))
        onboarding.password = "again"
        await onboarding.connect()
        XCTAssertEqual(onboarding.phase, .failed(.network("connection refused")))

        XCTAssertNil(keychain.read(service: SecretStore.keychainService, account: "gleb@example.org"))
        XCTAssertFalse(service.calls.contains("addAccount"))
        XCTAssertFalse(service.calls.contains("keychain"))
    }

    /// If the Keychain refuses, the account is not added.
    func testKeychainFailureStops() async throws {
        let (service, keychain, model) = await makeEmptyApp()
        keychain.failure = KeychainFailure()
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.setEmail("gleb@example.org")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "s3cret"

        await onboarding.connect()

        guard case .failed(.keychain(let text)) = onboarding.phase else {
            return XCTFail("expected a keychain failure, got \(onboarding.phase)")
        }
        XCTAssertFalse(text.contains("s3cret"))
        XCTAssertFalse(service.calls.contains("addAccount"))
        XCTAssertEqual(onboarding.password, "")
    }

    // MARK: Live updates

    /// A model with one synced account (password in the fake Keychain).
    ///
    /// - Returns: The service, keychain and model after one sync.
    private func makeSyncedApp() async -> (FakeMailService, FakeKeychain, AppModel) {
        let (service, keychain, model) = await makeEmptyApp()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([2, 3, 4], to: 10)
        try? keychain.write(service: SecretStore.keychainService, account: "me@example.com", password: "pw")
        await model.loadInitialState()
        await model.syncNow()
        return (service, keychain, model)
    }

    /// Push starts once per account after a successful sync, not on every sync.
    func testPushStartsOncePerAccount() async {
        let (service, _, model) = await makeSyncedApp()
        XCTAssertEqual(service.calls.filter { $0 == "startPush" }.count, 1)
        await model.syncNow()
        XCTAssertEqual(service.calls.filter { $0 == "startPush" }.count, 1)
        XCTAssertEqual(model.push.running, [1])
    }

    /// New mail refreshes the list and counts and keeps the selection and open thread.
    func testMailChangedKeepsSelection() async {
        let (service, _, model) = await makeSyncedApp()
        await model.open(3)
        service.addMessages([1], to: 10)

        await model.handle(.mailChanged(accountId: 1, newMessages: 1))

        XCTAssertEqual(model.list.rows.map(\.id), [2, 3, 4, 1])
        XCTAssertEqual(model.list.selectedID, 3)
        XCTAssertEqual(model.reader.state.row?.id, 3)
        XCTAssertEqual(model.sidebar.unread(of: .smart(.allInboxes)), 3)
    }

    /// A dropped connection shows "Offline, retrying in N s"; new mail clears it.
    func testPushDisconnected() async {
        let (_, _, model) = await makeSyncedApp()
        await model.handle(.pushDisconnected(accountId: 1, error: "reset", retryIn: 30))
        XCTAssertEqual(model.push.statusText, "Offline, retrying in 30 s")
        await model.handle(.mailChanged(accountId: 1, newMessages: 0))
        XCTAssertNil(model.push.statusText)
    }

    /// A reconnect clears "Offline, retrying in N s" even when no mail changed.
    func testReconnectWithoutNewMailClearsOffline() async {
        let (_, _, model) = await makeSyncedApp()
        await model.handle(.pushDisconnected(accountId: 1, error: "reset", retryIn: 5))
        XCTAssertEqual(model.push.statusText, "Offline, retrying in 5 s")
        await model.handle(.pushConnected(accountId: 1))
        XCTAssertNil(model.push.statusText)
        XCTAssertEqual(model.push.states[1], .live)
    }

    /// When the wait is over, or a check was asked for, the attempt under
    /// way reads "Connecting…" instead of the wait that has passed; the
    /// connection coming up clears it, and a new failure shows the next wait.
    func testReconnectAttemptReadsConnecting() async {
        let (_, _, model) = await makeSyncedApp()
        await model.handle(.pushDisconnected(accountId: 1, error: "reset", retryIn: 5))
        await model.handle(.pushConnecting(accountId: 1))
        XCTAssertEqual(model.push.statusText, "Connecting…")
        XCTAssertEqual(model.push.states[1], .connecting)
        XCTAssertEqual(model.accountStatus(1), .offline, "still without a live connection")
        await model.handle(.pushDisconnected(accountId: 1, error: "timeout", retryIn: 10))
        XCTAssertEqual(model.push.statusText, "Offline, retrying in 10 s")
        await model.handle(.pushConnecting(accountId: 1))
        await model.handle(.pushConnected(accountId: 1))
        XCTAssertNil(model.push.statusText)
        XCTAssertEqual(model.push.states[1], .live)
    }

    /// The first attempt of a healthy connection, and one of a refused
    /// sign-in, show nothing new.
    func testFirstAttemptIsQuietAndSignInFailedStays() async {
        let (_, _, model) = await makeSyncedApp()
        await model.handle(.pushConnecting(accountId: 1))
        XCTAssertNil(model.push.statusText)
        await model.handle(.pushLoginFailed(accountId: 1, error: "refused"))
        await model.handle(.pushConnecting(accountId: 1))
        XCTAssertEqual(model.push.statusText, "Sign-in failed")
    }

    /// A connection report does not hide a refused sign-in.
    func testConnectedKeepsSignInFailed() async {
        let (_, _, model) = await makeSyncedApp()
        await model.handle(.pushLoginFailed(accountId: 1, error: "refused"))
        await model.handle(.pushConnected(accountId: 1))
        XCTAssertEqual(model.push.statusText, "Sign-in failed")
    }

    /// A refused password shows "Sign-in failed"; fixing it restarts push.
    func testLoginFailedAndPasswordFixRestartsPush() async throws {
        let (service, keychain, model) = await makeSyncedApp()
        await model.handle(.pushLoginFailed(accountId: 1, error: "refused"))
        XCTAssertEqual(model.push.statusText, "Sign-in failed")
        XCTAssertEqual(model.push.loginFailedAccount, 1)

        model.beginSignInFix(for: 1)
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        XCTAssertEqual(onboarding.step, .form)
        XCTAssertEqual(onboarding.email, "me@example.com")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "new-pass"
        await onboarding.connect()

        XCTAssertEqual(service.calls.filter { $0 == "startPush" }.count, 2, "push restarted after the fix")
        XCTAssertEqual(keychain.read(service: SecretStore.keychainService, account: "me@example.com"), "new-pass")
        XCTAssertNil(model.push.statusText)
        XCTAssertEqual(model.sidebar.accounts.count, 1, "the fix updates the account, it does not add one")
    }

    /// The relay hands events from a background thread to the main actor.
    func testRelayDeliversOnMainActor() async {
        let delivered: XCTestExpectation = expectation(description: "delivered")
        let relay: CoreEventRelay = CoreEventRelay { event in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(event, .mailChanged(accountId: 7, newMessages: 2))
            delivered.fulfill()
        }
        DispatchQueue.global().async {
            relay.onEvent(event: .mailChanged(accountId: 7, newMessages: 2))
        }
        await fulfillment(of: [delivered], timeout: 5)
    }

    // MARK: Quit

    /// Quit saves changed drafts and waits for them.
    func testQuitWaitsForDraftSaves() async throws {
        let (service, _, model) = await makeSyncedApp()
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        draft.setSubject("Unsaved")
        service.saveDelay = 0.2

        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))

        XCTAssertEqual(prepared, .saved)
        XCTAssertNotNil(draft.savedDraftID)
        XCTAssertFalse(service.pushing.isEmpty, "saving stops nothing yet")
        await model.stopForQuit()
        XCTAssertTrue(service.pushing.isEmpty, "push stops on quit")
        XCTAssertNil(service.observer, "the observer is detached")
    }

    /// Quit gives up after the bound when saving hangs.
    func testQuitGivesUpAfterTheBound() async throws {
        let (service, _, model) = await makeSyncedApp()
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        draft.setSubject("Slow")
        service.saveDelay = 2

        let start: Date = Date()
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .milliseconds(200))

        XCTAssertEqual(prepared, .timedOut([draft.id]))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    // MARK: Palette

    /// Every command is in the palette with a title; mailboxes are there to go to.
    func testEveryCommandInThePalette() async {
        let (_, _, model) = await makeSyncedApp()
        let entries: [PaletteEntry] = model.paletteEntries()
        for command in MailCommand.allCases {
            XCTAssertFalse(command.title.isEmpty, "\(command)")
            // Selection keys have no design in the palette.
            XCTAssertEqual(
                entries.contains { $0.action == .command(command) }, command.group != .selection, "\(command)")
            _ = command.icon
            _ = command.group
            _ = command.menuTitle
        }
        XCTAssertTrue(entries.contains { $0.action == .goTo(.smart(.trash)) && $0.title == "Go to Trash" })
        XCTAssertTrue(entries.contains { $0.action == .goTo(.mailbox(id: 10)) && $0.title == "Go to me@example.com Inbox" })
    }

    /// Unavailable commands carry a reason; running one shows it instead of acting.
    func testDisabledReasons() async {
        let (_, _, model) = await makeSyncedApp()
        model.openPalette()
        let archive: PaletteEntry? = model.palette.entries.first { $0.action == .command(.archive) }
        XCTAssertEqual(archive?.disabledReason, "Open a message first")
        let forward: PaletteEntry? = model.palette.entries.first { $0.action == .command(.forward) }
        XCTAssertEqual(forward?.disabledReason, "Open a message first")

        await model.open(2)
        model.openPalette()
        XCTAssertNil(model.palette.entries.first { $0.action == .command(.archive) }?.disabledReason)
        XCTAssertEqual(model.palette.context, "Actions for “Subject 2”")
    }

    /// Fuzzy filtering ranks prefix and word-start matches first; Return runs; Esc closes.
    func testFilteringRankingAndRunning() async {
        let (service, _, model) = await makeSyncedApp()
        await model.open(2)
        model.openPalette()

        model.palette.query = "arch"
        XCTAssertEqual(model.palette.results.first?.title, "Archive")
        model.palette.query = "mau"
        XCTAssertEqual(model.palette.results.first?.title, "Mark as Unread")
        XCTAssertTrue(model.palette.entries.contains { $0.action == .command(.openCommandPalette) })
        model.palette.query = "command pal"
        XCTAssertFalse(
            model.palette.results.contains { $0.action == .command(.openCommandPalette) }, "the open palette is no answer")
        model.palette.query = "zzq"
        XCTAssertTrue(model.palette.results.isEmpty)
        XCTAssertNil(PaletteMatcher.score("ab", in: "ba"))
        // A word that starts with the query counts wherever it stands in the title.
        XCTAssertEqual(
            PaletteMatcher.score("markd", in: "Copy Message as Markdown"),
            PaletteMatcher.score("markd", in: "Copy Conversation as Markdown"))
        XCTAssertGreaterThan(
            PaletteMatcher.score("markd", in: "Copy Message as Markdown") ?? 0, PaletteMatcher.score("markd", in: "Mark as Unread") ?? 0)
        XCTAssertGreaterThan(PaletteMatcher.score("tr", in: "Trash") ?? 0, PaletteMatcher.score("tr", in: "Go to Starred") ?? 0)

        model.palette.query = "arch"
        model.palette.move(by: 5)
        model.palette.move(by: -10)
        XCTAssertEqual(model.palette.highlighted, 0, "the highlight is clamped")
        let entry: PaletteEntry = try! XCTUnwrap(model.palette.selected)
        await model.startPaletteEntry(entry).value

        XCTAssertFalse(model.palette.isOpen)
        XCTAssertEqual(service.calls.filter { $0 == "archiveThread" }.count, 1)

        model.openPalette()
        model.palette.close()
        XCTAssertFalse(model.palette.isOpen)
    }

    /// "Go to" entries select the sidebar row.
    func testGoTo() async {
        let (_, _, model) = await makeSyncedApp()
        model.openPalette()
        let trash: PaletteEntry = try! XCTUnwrap(model.palette.entries.first { $0.action == .goTo(.smart(.trash)) })
        await model.startPaletteEntry(trash).value
        XCTAssertEqual(model.sidebar.selection, .smart(.trash))
    }

    // MARK: Thread counts

    /// The meta line counts the conversation's messages (the row's count is
    /// now the whole thread, so there is no "· N in <mailbox>" part any more).
    func testThreadCountText() {
        XCTAssertEqual(ThreadHeader.countText(shown: 1), "")
        XCTAssertEqual(ThreadHeader.countText(shown: 3), " · 3 messages")
    }
}
