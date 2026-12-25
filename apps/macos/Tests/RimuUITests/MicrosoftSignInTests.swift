import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Sign-in with Microsoft (Figma "27 · Sign in with Microsoft"): the step
/// opened by "Sign in with Outlook", the "Other IMAP account" form with a
/// Microsoft IMAP host, "Sign in again" for an account that signs in with
/// Microsoft, the order of the steps, secrecy of the refresh token,
/// cancelling, error messages and keeping a replaced refresh token. All
/// fakes: no browser, no Microsoft, no Keychain.
@MainActor
final class MicrosoftSignInTests: XCTestCase {
    /// The refresh token the fake Microsoft returns.
    private let token: String = "M.C5-refresh-token-SECRET"

    /// The fakes of one run.
    struct Rig {
        /// The core.
        let service: FakeMailService
        /// The Keychain stand-in.
        let keychain: OnboardingPaletteLiveTests.FakeKeychain
        /// URLs the opener was asked to open.
        let opened: LockedBox<[String]>
        /// The model.
        let model: AppModel
    }

    /// An app with the accounts `setUp` adds, a fake Keychain and a recording opener.
    ///
    /// - Parameter setUp: Prepares the fake before the model loads.
    /// - Returns: The rig.
    private func makeRig(_ setUp: (FakeMailService, OnboardingPaletteLiveTests.FakeKeychain) -> Void = { _, _ in }) async -> Rig {
        let service: FakeMailService = FakeMailService()
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        keychain.log = service
        setUp(service, keychain)
        let opened: LockedBox<[String]> = LockedBox([])
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let model: AppModel = AppModel(
            service: service,
            secrets: secrets,
            searchDebounce: .zero,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {},
                urlOpener: BrowserURLOpener(open: { url in opened.update { $0.append(url) } }))
        )
        await model.loadInitialState()
        return Rig(service: service, keychain: keychain, opened: opened, model: model)
    }

    /// A rig with one account that signs in with Microsoft (id 1, an old
    /// token in the Keychain) and a scripted Microsoft.
    ///
    /// - Parameters:
    ///   - results: What Microsoft sign-in returns, in order.
    ///   - delay: How long each sign-in blocks.
    /// - Returns: The rig.
    private func makeMicrosoftRig(_ results: [Result<String, Error>], delay: TimeInterval = 0) async -> Rig {
        await makeRig { service, keychain in
            service.addAccount(id: 1, email: "gleb@outlook.com", auth: .microsoft)
            service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            try? keychain.write(service: SecretStore.keychainService, account: "gleb@outlook.com", password: "old-token")
            service.scriptMicrosoft(results, delay: delay)
        }
    }

    /// Open Add Account on the Microsoft step, as "Sign in with Outlook" does.
    ///
    /// - Parameter rig: The rig.
    /// - Returns: The onboarding model, with a name and an outlook.com address.
    private func addOutlook(_ rig: Rig) throws -> OnboardingModel {
        rig.model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        onboarding.hostingDelay = .zero
        onboarding.choose(.outlook)
        onboarding.name = "Gleb Vodovozov"
        onboarding.setEmail("gleb@outlook.com")
        return onboarding
    }

    /// The core calls made since a point in the call log, limited to the sign-in sequence.
    ///
    /// - Parameters:
    ///   - rig: The rig.
    ///   - count: The length of the call log at that point.
    /// - Returns: The later calls of the sequence.
    private func steps(_ rig: Rig, since count: Int) -> [String] {
        rig.service.calls.dropFirst(count).filter {
            ["signInWithMicrosoft", "signInWithGoogle", "checkLogin", "keychain", "addAccount", "startPush", "sync"].contains($0)
        }
    }

    /// Every user-visible string of the onboarding model, to check the token never appears.
    ///
    /// - Parameter onboarding: The model.
    /// - Returns: The strings.
    private func publishedText(_ onboarding: OnboardingModel) -> [String] {
        var texts: [String] = [onboarding.password, onboarding.name, onboarding.email, onboarding.title, onboarding.subtitle]
        if case .failed(let error) = onboarding.phase {
            texts.append(error.text)
        }
        texts.append(String(describing: onboarding.phase))
        return texts
    }

    /// The welcome screen offers Outlook only in a build with a Microsoft
    /// client, whether or not it has a Google one, and knows that before a
    /// provider is chosen or anything is typed; Gmail always needs an app password.
    func testWelcomeButtonsFollowTheBuild() async throws {
        for google: Bool in [true, false] {
            for microsoft: Bool in [true, false] {
                let rig: Rig = await makeRig { service, _ in
                    service.scriptGoogle([], available: google)
                    service.scriptMicrosoft([], available: microsoft)
                }
                rig.model.beginOnboarding()
                let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
                await onboarding.availabilityTask?.value
                XCTAssertEqual(onboarding.step, .welcome)
                XCTAssertEqual(onboarding.microsoftAvailable, microsoft)
                XCTAssertEqual(onboarding.offersOutlook, microsoft)
                XCTAssertEqual(
                    onboarding.outlookButtonTitle, microsoft ? "Sign in with Outlook" : "Outlook, not in this build")
                XCTAssertEqual(GmailSetup.buttonTitle, "Gmail with an app password")
            }
        }
    }

    /// In a build without a Microsoft client the "Other IMAP account" form
    /// says so for a Microsoft host and does not offer the sign-in.
    func testFormWithMicrosoftHostFollowsTheBuild() async throws {
        for available: Bool in [true, false] {
            let rig: Rig = await makeRig { service, _ in service.scriptMicrosoft([.success(self.token)], available: available) }
            rig.model.beginOnboarding()
            let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
            await onboarding.availabilityTask?.value
            onboarding.choose(.other)
            onboarding.setEmail("gleb@outlook.com")
            onboarding.imapHost = "outlook.office365.com"
            onboarding.smtpHost = "smtp-mail.outlook.com"
            onboarding.smtpPort = "587"
            XCTAssertTrue(onboarding.showsMicrosoftNotice)
            XCTAssertEqual(onboarding.canContinueWithMicrosoft, available)
            XCTAssertEqual(
                onboarding.microsoftNotice, available ? MicrosoftSetup.notice : OnboardingError.microsoftUnavailable.text)
            let id: Int64? = await onboarding.continueWithMicrosoft()
            XCTAssertEqual(id != nil, available)
            XCTAssertEqual(rig.service.calls.contains("signInWithMicrosoft"), available)
        }
    }

    /// "Sign in with Outlook" opens the Microsoft step with the frame's
    /// words; Back returns to the welcome screen.
    func testOutlookButtonOpensTheMicrosoftStep() async throws {
        let rig: Rig = await makeRig()
        rig.model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)

        onboarding.choose(.outlook)

        XCTAssertEqual(onboarding.step, .microsoft)
        XCTAssertEqual(onboarding.title, "Sign in with Outlook")
        XCTAssertEqual(
            onboarding.subtitle, "You sign in on Microsoft’s page in your browser. Rimu never sees your password.")
        XCTAssertEqual(MicrosoftSetup.continueTitle, "Continue with Microsoft")
        XCTAssertFalse(onboarding.usesGmailGuide)
        XCTAssertFalse(onboarding.usesMicrosoftSignIn, "that is the form's state")
        XCTAssertEqual(onboarding.microsoftBlocker, "Enter your e-mail address.")
        XCTAssertFalse(onboarding.canContinueWithMicrosoft)
        onboarding.setEmail("gleb@outlook.com")
        XCTAssertNil(onboarding.microsoftBlocker)
        XCTAssertTrue(onboarding.canContinueWithMicrosoft)
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        XCTAssertFalse(rig.service.calls.contains("guessServers"), "the step shows no servers")
        XCTAssertTrue(rig.service.serverSearches.addresses.isEmpty)

        onboarding.back()
        XCTAssertEqual(onboarding.step, .welcome)
    }

    /// The Microsoft path runs sign-in → check → Keychain → addAccount(.microsoft) → push → sync
    /// with Outlook's servers, opens the URL the core supplies, and keeps no token.
    func testMicrosoftPathOrder() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptMicrosoft([.success(self.token)]) }
        let onboarding: OnboardingModel = try addOutlook(rig)
        let before: Int = rig.service.calls.count

        let id: Int64? = await onboarding.continueWithMicrosoft()

        XCTAssertNotNil(id)
        XCTAssertEqual(
            steps(rig, since: before), ["signInWithMicrosoft", "checkLogin", "keychain", "addAccount", "startPush", "sync"])
        XCTAssertEqual(rig.service.checkedAuth, [.microsoft])
        XCTAssertEqual(rig.service.microsoftHints, ["gleb@outlook.com"])
        XCTAssertEqual(rig.service.checkedUsernames, ["gleb@outlook.com"])
        XCTAssertEqual(rig.service.checkedServers, [FakeMailService.outlookServerInfo])
        XCTAssertEqual(rig.service.addedServers, [FakeMailService.outlookServerInfo])
        XCTAssertEqual(rig.opened.value, [FakeMailService.microsoftSignInURL], "the opener gets the core's URL")
        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@outlook.com"), token)
        XCTAssertEqual(rig.model.sidebar.accounts.first?.auth, .microsoft)
        XCTAssertFalse(publishedText(onboarding).contains { $0.contains(token) })
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// A Microsoft 365 address on its own domain gets Outlook's servers on
    /// the step, not a guess from the domain.
    func testCustomDomainUsesOutlookServers() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptMicrosoft([.success(self.token)]) }
        let onboarding: OnboardingModel = try addOutlook(rig)
        onboarding.setEmail("gleb@contoso.example")

        let id: Int64? = await onboarding.continueWithMicrosoft()

        XCTAssertNotNil(id)
        XCTAssertFalse(rig.service.calls.contains("guessServers"))
        XCTAssertEqual(rig.service.addedServers, [FakeMailService.outlookServerInfo])
        XCTAssertEqual(rig.service.microsoftHints, ["gleb@contoso.example"])
    }

    /// The "Other IMAP account" form with a Microsoft host runs the same
    /// flow with the servers and the user name as typed; the typed password
    /// is dropped unused.
    func testFormWithMicrosoftHostRunsTheSameFlow() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptMicrosoft([.success(self.token)]) }
        rig.model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        onboarding.hostingDelay = .zero
        onboarding.choose(.other)
        onboarding.name = "Gleb"
        onboarding.setEmail("gleb@outlook.com")
        await onboarding.hostingTask?.value
        await onboarding.guessTask?.value
        XCTAssertTrue(onboarding.usesMicrosoftSignIn)
        XCTAssertTrue(onboarding.showsMicrosoftNotice)
        onboarding.smtpHost = "smtp.office365.com"
        onboarding.setUsername("gleb.v@outlook.com")
        onboarding.password = "typed-by-habit"
        let before: Int = rig.service.calls.count

        let id: Int64? = await onboarding.continueWithMicrosoft()

        XCTAssertNotNil(id)
        XCTAssertEqual(
            steps(rig, since: before), ["signInWithMicrosoft", "checkLogin", "keychain", "addAccount", "startPush", "sync"])
        let typed: ServerInfo = ServerInfo(
            imapHost: "outlook.office365.com", imapPort: 993, smtpHost: "smtp.office365.com", smtpPort: 587, imapSecurity: .tls)
        XCTAssertEqual(rig.service.checkedServers, [typed])
        XCTAssertEqual(rig.service.addedServers, [typed])
        XCTAssertEqual(rig.service.microsoftHints, ["gleb.v@outlook.com"])
        XCTAssertEqual(rig.service.checkedUsernames, ["gleb.v@outlook.com"])
        XCTAssertEqual(rig.service.addedUsernames, ["gleb.v@outlook.com"])
        XCTAssertEqual(rig.service.checkedAuth, [.microsoft])
        XCTAssertEqual(onboarding.password, "")
        XCTAssertFalse(rig.service.receivedPasswords.contains("typed-by-habit"), "the password goes nowhere")
        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@outlook.com"), token)
    }

    /// In the form, the notice gives way to the checks box while the browser
    /// step runs and after a failure; the button stays Microsoft's.
    func testFormNoticeGivesWayToTheChecks() async throws {
        let rig: Rig = await makeRig { service, _ in
            service.scriptMicrosoft([.failure(RimuError.Login(message: "access_denied"))])
        }
        rig.model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        onboarding.choose(.other)
        onboarding.setEmail("gleb@outlook.com")
        onboarding.imapHost = "outlook.office365.com"
        onboarding.smtpHost = "smtp-mail.outlook.com"
        onboarding.smtpPort = "587"
        XCTAssertTrue(onboarding.showsMicrosoftNotice)

        await onboarding.continueWithMicrosoft()

        XCTAssertEqual(onboarding.phase, .failed(.microsoftRefused("access_denied")))
        XCTAssertFalse(onboarding.showsMicrosoftNotice)
        XCTAssertTrue(onboarding.usesMicrosoftSignIn)
        XCTAssertTrue(onboarding.canContinueWithMicrosoft, "it can be tried again")

        onboarding.imapHost = ""
        XCTAssertFalse(onboarding.usesMicrosoftSignIn, "without a Microsoft host the form is the password form again")
        onboarding.imapHost = "outlook.office365.com"
        onboarding.smtpHost = ""
        XCTAssertEqual(onboarding.microsoftBlocker, "Enter the IMAP and SMTP servers.")
        XCTAssertFalse(onboarding.canContinueWithMicrosoft)
    }

    /// A failure after sign-in keeps no token and shows none.
    func testTokenNotKeptAfterFailure() async throws {
        let rig: Rig = await makeMicrosoftRig([.success(token)])
        rig.service.failLogin(with: RimuError.Login(message: "refused \(token)"))
        rig.model.beginSignInFix(for: 1)
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        let before: Int = rig.service.calls.count

        await onboarding.continueWithMicrosoft()

        XCTAssertEqual(onboarding.phase, .failed(.microsoftRefused("refused \(token)")))
        XCTAssertFalse(OnboardingError.microsoftRefused("x").text.contains("x"), "the shown text never carries the core's message")
        XCTAssertFalse(publishedText(onboarding).dropLast().contains { $0.contains(token) })
        XCTAssertFalse(steps(rig, since: before).contains("addAccount"))
        XCTAssertEqual(
            rig.keychain.read(service: SecretStore.keychainService, account: "gleb@outlook.com"), "old-token",
            "the Keychain item is not replaced")
    }

    /// Cancelling abandons the wait; a late result is ignored and nothing is added.
    func testCancelIgnoresALateResult() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptMicrosoft([.success(self.token)], delay: 0.3) }
        let onboarding: OnboardingModel = try addOutlook(rig)
        let before: Int = rig.service.calls.count

        let attempt: Task<Int64?, Never> = Task { await onboarding.continueWithMicrosoft() }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(onboarding.phase, .waitingForBrowser)
        XCTAssertFalse(onboarding.canContinueWithMicrosoft, "one attempt at a time")
        onboarding.cancelMicrosoftSignIn()
        XCTAssertEqual(onboarding.phase, .editing)
        let result: Int64? = await attempt.value

        XCTAssertNil(result)
        XCTAssertEqual(onboarding.phase, .editing)
        XCTAssertEqual(steps(rig, since: before), ["signInWithMicrosoft"])
        XCTAssertNil(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@outlook.com"))
    }

    /// Login, Network and Invalid from sign-in read differently, and a build
    /// without a client id says so plainly.
    func testSignInErrorsAreDistinct() async throws {
        let rig: Rig = await makeRig { service, _ in
            service.scriptMicrosoft([
                .failure(RimuError.Login(message: "cancelled")),
                .failure(RimuError.Network(message: "timed out")),
                .failure(RimuError.Invalid(message: "not configured")),
            ])
        }
        let onboarding: OnboardingModel = try addOutlook(rig)
        let before: Int = rig.service.calls.count
        var texts: [String] = []
        let expected: [OnboardingError] = [.microsoftRefused("cancelled"), .network("timed out"), .microsoftUnavailable]
        for error in expected {
            await onboarding.continueWithMicrosoft()
            XCTAssertEqual(onboarding.phase, .failed(error))
            texts.append(error.text)
        }
        XCTAssertEqual(Set(texts).count, 3)
        XCTAssertEqual(
            OnboardingError.microsoftRefused("").text,
            "Microsoft sign-in did not complete: it was cancelled, or Microsoft refused it. Try again.")
        XCTAssertEqual(OnboardingError.microsoftUnavailable.text, "Sign in with Microsoft isn’t available in this build of Rimu.")
        XCTAssertFalse(steps(rig, since: before).contains("checkLogin"))
    }

    /// "Sign in again" for an account that signs in with Microsoft: the
    /// Microsoft step under the "Sign in again" title, the address fixed, the
    /// account's own servers and user name kept, the Keychain item replaced
    /// and push restarted. No switch to an app password is offered.
    func testFixForMicrosoftAccount() async throws {
        let kept: ServerInfo = ServerInfo(
            imapHost: "outlook.office365.com", imapPort: 993, smtpHost: "smtp.office365.com", smtpPort: 587, imapSecurity: .tls)
        let rig: Rig = await makeRig { service, keychain in
            service.addAccount(id: 1, email: "gleb@contoso.example", auth: .microsoft, username: "gleb@contoso.onmicrosoft.com")
            service.setAccountServers(kept, for: 1)
            service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            try? keychain.write(service: SecretStore.keychainService, account: "gleb@contoso.example", password: "old-token")
            service.scriptMicrosoft([.success(self.token)])
        }
        await rig.model.syncNow()
        let pushesBefore: Int = rig.service.calls.filter { $0 == "startPush" }.count

        await rig.model.handle(.pushLoginFailed(accountId: 1, error: "invalid_grant"))
        rig.model.beginSignInFix(for: 1)
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        XCTAssertEqual(onboarding.step, .microsoft)
        XCTAssertEqual(onboarding.title, "Sign in again")
        XCTAssertEqual(onboarding.subtitle, MicrosoftSetup.subtitle)
        XCTAssertFalse(onboarding.canSwitchToAppPassword)
        onboarding.setEmail("other@outlook.com")
        XCTAssertEqual(onboarding.email, "gleb@contoso.example", "the address is fixed")

        await onboarding.continueWithMicrosoft()

        XCTAssertEqual(rig.service.microsoftHints, ["gleb@contoso.onmicrosoft.com"])
        XCTAssertEqual(rig.service.checkedUsernames.last, "gleb@contoso.onmicrosoft.com")
        XCTAssertEqual(rig.service.checkedServers.last, kept, "the account's servers are kept")
        XCTAssertEqual(rig.service.addedServers.last, kept)
        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@contoso.example"), token)
        XCTAssertEqual(rig.service.calls.filter { $0 == "startPush" }.count, pushesBefore + 1, "push restarted")
        XCTAssertEqual(rig.model.sidebar.accounts.first?.auth, .microsoft)
    }

    /// A refresh token Microsoft replaced during the sign-in check is the
    /// one stored; one replaced during a sync round is stored after it. A
    /// password and a Google token are never asked about.
    func testAReplacedRefreshTokenIsStored() async throws {
        let rig: Rig = await makeRig { service, keychain in
            service.addAccount(id: 2, email: "me@example.org")
            service.addAccount(id: 3, email: "g@gmail.com", auth: .google)
            service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
            service.addMailbox(id: 30, accountID: 3, name: "INBOX", kind: .inbox)
            try? keychain.write(service: SecretStore.keychainService, account: "me@example.org", password: "pw")
            try? keychain.write(service: SecretStore.keychainService, account: "g@gmail.com", password: "google-token")
            service.scriptMicrosoft([.success(self.token)])
            service.rotate(self.token, to: "second-token")
            service.rotate("pw", to: "never-asked")
            service.rotate("google-token", to: "never-asked")
        }
        let onboarding: OnboardingModel = try addOutlook(rig)

        await onboarding.continueWithMicrosoft()

        let key: String = SecretStore.keychainService
        XCTAssertEqual(rig.keychain.read(service: key, account: "gleb@outlook.com"), "second-token")

        rig.service.rotate("second-token", to: "third-token")
        await rig.model.syncNow()

        XCTAssertEqual(rig.keychain.read(service: key, account: "gleb@outlook.com"), "third-token")
        XCTAssertEqual(rig.keychain.read(service: key, account: "me@example.org"), "pw")
        XCTAssertEqual(rig.keychain.read(service: key, account: "g@gmail.com"), "google-token")
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// Every sign-in method has its account subtitle, its step when fixing
    /// and a rotation rule.
    func testEverySignInMethodIsHandled() async {
        let expected: [(AuthMethod, String, OnboardingModel.Step, Bool)] = [
            (.password, "a@example.org · IMAP · app password", .form, false),
            (.google, "a@example.org · Gmail · Google sign-in", .google, false),
            (.microsoft, "a@example.org · Outlook · Microsoft sign-in", .microsoft, true),
        ]
        for (auth, subtitle, step, rotates) in expected {
            let account: AccountInfo = AccountInfo(
                id: 1, email: "a@example.org", username: "a@example.org", displayName: "A", signature: "", canSync: true,
                auth: auth, usesLabels: false, addresses: [])
            XCTAssertEqual(AccountText.subtitle(of: account), subtitle)
            XCTAssertEqual(SecretRotation.rotates(auth), rotates)
            let rig: Rig = await makeRig()
            rig.model.beginSignInFix(account: account)
            XCTAssertEqual(rig.model.onboarding?.step, step)
        }
    }
}
