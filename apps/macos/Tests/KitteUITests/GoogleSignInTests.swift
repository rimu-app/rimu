import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// "Sign in with Gmail" with Google sign-in: order, secrecy of the refresh
/// token, cancelling, the fallback, error messages and the Fix… flow. All
/// fakes: no browser, no Google, no Keychain.
@MainActor
final class GoogleSignInTests: XCTestCase {
    /// The refresh token the fake Google returns.
    private let token: String = "1//refresh-token-SECRET"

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

    /// An app with no accounts (or the given one), a fake Keychain and a recording opener.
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
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("kitte-none-\(UUID().uuidString)"),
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

    /// Start onboarding and choose Gmail once availability is known.
    ///
    /// - Parameter rig: The rig.
    /// - Returns: The onboarding model.
    private func chooseGmail(_ rig: Rig) async throws -> OnboardingModel {
        rig.model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        await onboarding.availabilityTask?.value
        onboarding.choose(.gmail)
        return onboarding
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

    /// The Gmail path runs sign-in → check → Keychain → addAccount(.google) → sync → push,
    /// opens the URL the core supplies, and keeps no token.
    func testGmailPathOrder() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptGoogle([.success(token)]) }
        let onboarding: OnboardingModel = try await chooseGmail(rig)
        XCTAssertEqual(onboarding.step, .google)
        onboarding.name = "Gleb"
        onboarding.setEmail("gleb@gmail.com")
        XCTAssertNil(onboarding.googleBlocker)

        let id: Int64? = await onboarding.continueWithGoogle()

        XCTAssertNotNil(id)
        let steps: [String] = rig.service.calls.filter {
            ["signInWithGoogle", "checkLogin", "keychain", "addAccount", "startPush", "sync"].contains($0)
        }
        XCTAssertEqual(steps, ["signInWithGoogle", "checkLogin", "keychain", "addAccount", "startPush", "sync"])
        XCTAssertEqual(rig.service.checkedAuth, [.google])
        XCTAssertEqual(rig.service.signInHints, ["gleb@gmail.com"])
        XCTAssertEqual(rig.opened.value, [FakeMailService.signInURL], "the opener gets the core's URL")
        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@gmail.com"), token)
        XCTAssertEqual(rig.model.sidebar.accounts.first?.auth, .google)
        XCTAssertEqual(rig.service.receivedPasswords.filter { $0 == token }.count, 2, "check and push got the token")
        XCTAssertEqual(rig.service.syncPasswords[try XCTUnwrap(id)], token, "sync got the token")
        XCTAssertFalse(publishedText(onboarding).contains { $0.contains(token) })
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// A Google Workspace address on its own domain gets Gmail's servers, not a
    /// guess from the domain (which would not resolve).
    func testWorkspaceDomainUsesGoogleServers() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptGoogle([.success(token)]) }
        let onboarding: OnboardingModel = try await chooseGmail(rig)
        onboarding.name = "Someone"
        onboarding.setEmail("someone@workspace.example")
        let guessesBefore: Int = rig.service.calls.filter { $0 == "guessServers" }.count

        let id: Int64? = await onboarding.continueWithGoogle()

        XCTAssertNotNil(id)
        XCTAssertEqual(rig.service.calls.filter { $0 == "guessServers" }.count, guessesBefore, "no guess for Google sign-in")
        XCTAssertEqual(rig.service.checkedServers.last, FakeMailService.googleServerInfo)
        XCTAssertEqual(rig.service.addedServers.last, FakeMailService.googleServerInfo)
        XCTAssertEqual(rig.model.sidebar.accounts.first?.email, "someone@workspace.example")
    }

    /// A failure after sign-in keeps no token and shows none.
    func testTokenNotKeptAfterFailure() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptGoogle([.success(token)]) }
        rig.service.failLogin(with: KitteError.Login(message: "refused \(token)"))
        let onboarding: OnboardingModel = try await chooseGmail(rig)
        onboarding.setEmail("gleb@gmail.com")

        await onboarding.continueWithGoogle()

        XCTAssertEqual(onboarding.phase, .failed(.googleRefused("refused \(token)")))
        XCTAssertFalse(OnboardingError.googleRefused("x").text.contains("x"), "the shown text never carries the core's message")
        if case .failed(let error) = onboarding.phase {
            XCTAssertFalse(error.text.contains(token))
        }
        XCTAssertFalse(rig.service.calls.contains("addAccount"))
        XCTAssertNil(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@gmail.com"))
    }

    /// Cancelling abandons the wait; a late result is ignored and nothing is added.
    func testCancelIgnoresALateResult() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptGoogle([.success(token)], delay: 0.3) }
        let onboarding: OnboardingModel = try await chooseGmail(rig)
        onboarding.setEmail("gleb@gmail.com")

        let attempt: Task<Int64?, Never> = Task { await onboarding.continueWithGoogle() }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(onboarding.phase, .waitingForBrowser)
        onboarding.cancelGoogleSignIn()
        XCTAssertEqual(onboarding.phase, .editing)
        let result: Int64? = await attempt.value

        XCTAssertNil(result)
        XCTAssertEqual(onboarding.phase, .editing)
        XCTAssertFalse(rig.service.calls.contains("checkLogin"))
        XCTAssertFalse(rig.service.calls.contains("addAccount"))
        XCTAssertNil(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@gmail.com"))
    }

    /// Without a Google client the Gmail button falls back to the app-password form, saying so.
    func testUnavailableFallsBackToPasswordForm() async throws {
        let rig: Rig = await makeRig { service, _ in service.scriptGoogle([], available: false) }
        let onboarding: OnboardingModel = try await chooseGmail(rig)
        XCTAssertEqual(onboarding.googleAvailable, false)
        XCTAssertEqual(onboarding.step, .form)
        XCTAssertTrue(onboarding.subtitle.contains("not available in this build"))
        XCTAssertTrue(onboarding.subtitle.contains("app password"))
    }

    /// Login, Network and Invalid from sign-in read differently.
    func testSignInErrorsAreDistinct() async throws {
        let rig: Rig = await makeRig { service, _ in
            service.scriptGoogle([
                .failure(KitteError.Login(message: "cancelled")),
                .failure(KitteError.Network(message: "timed out")),
                .failure(KitteError.Invalid(message: "not configured")),
            ])
        }
        let onboarding: OnboardingModel = try await chooseGmail(rig)
        onboarding.setEmail("gleb@gmail.com")
        var texts: [String] = []
        let expected: [OnboardingError] = [.googleRefused("cancelled"), .network("timed out"), .googleUnavailable]
        for error in expected {
            await onboarding.continueWithGoogle()
            XCTAssertEqual(onboarding.phase, .failed(error))
            texts.append(error.text)
        }
        XCTAssertEqual(Set(texts).count, 3)
        XCTAssertFalse(rig.service.calls.contains("checkLogin"))
    }

    /// Fix… for a Google account signs in again, replaces the Keychain item and restarts push;
    /// a password account still gets the password form.
    func testFixForGoogleAccount() async throws {
        let rig: Rig = await makeRig { service, keychain in
            service.addAccount(id: 1, email: "gleb@gmail.com", auth: .google)
            service.addAccount(id: 2, email: "me@example.org")
            service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
            try? keychain.write(service: SecretStore.keychainService, account: "gleb@gmail.com", password: "old-token")
            try? keychain.write(service: SecretStore.keychainService, account: "me@example.org", password: "pw")
            service.scriptGoogle([.success(token)])
        }
        await rig.model.loadInitialState()
        await rig.model.syncNow()
        XCTAssertEqual(rig.service.calls.filter { $0 == "startPush" }.count, 2)

        await rig.model.handle(.pushLoginFailed(accountId: 1, error: "revoked"))
        rig.model.beginSignInFix(for: 1)
        let onboarding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        XCTAssertEqual(onboarding.step, .google)
        XCTAssertEqual(onboarding.email, "gleb@gmail.com")
        XCTAssertFalse(onboarding.subtitle.contains("password") && !onboarding.subtitle.contains("Google password"))
        onboarding.setEmail("other@gmail.com")
        XCTAssertEqual(onboarding.email, "gleb@gmail.com", "the address is fixed")

        await onboarding.continueWithGoogle()

        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@gmail.com"), token)
        XCTAssertEqual(rig.service.calls.filter { $0 == "startPush" }.count, 3, "push restarted")
        XCTAssertNil(rig.model.push.statusText)
        XCTAssertEqual(rig.model.sidebar.accounts.count, 2)

        rig.model.onboardingClosed()
        rig.model.beginSignInFix(for: 2)
        XCTAssertEqual(rig.model.onboarding?.step, .form, "password accounts keep the password form")
    }

    /// A refused sync sign-in offers Fix… too.
    func testSyncSignInFailureOffersFix() async {
        let rig: Rig = await makeRig { service, keychain in
            service.addAccount(id: 1, email: "gleb@gmail.com", auth: .google)
            service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            try? keychain.write(service: SecretStore.keychainService, account: "gleb@gmail.com", password: "old-token")
            service.failSync(with: KitteError.Login(message: "invalid_grant"), for: 1)
        }
        await rig.model.loadInitialState()
        await rig.model.syncNow()
        XCTAssertEqual(rig.model.sync.status.text, "Sign-in failed")
        XCTAssertEqual(rig.model.sync.signInFailedAccounts, [1])
    }
}
