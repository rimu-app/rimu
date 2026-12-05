import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Switching an account that signs in with Google to an app password (Figma
/// "Onboarding · Switch to an app password"): where the button is offered,
/// the form and the way back, the order of a switch, and what a refused
/// password or a failed account update leave behind. All fakes: no network,
/// no browser, no Keychain.
@MainActor
final class SwitchToAppPasswordTests: XCTestCase {
    /// The refresh token the account signs in with before the switch.
    private let oldToken: String = "1//refresh-token-OLD"
    /// An app password as Google shows it.
    private let spaced: String = "abcd efgh ijkl mnop"
    /// The same app password as it is sent and stored.
    private let joined: String = "abcdefghijklmnop"
    /// The account's address.
    private let email: String = "gleb@gmail.com"

    /// The fakes of one run.
    struct Rig {
        /// The core.
        let service: FakeMailService
        /// The Keychain stand-in.
        let keychain: OnboardingPaletteLiveTests.FakeKeychain
        /// The window model.
        let model: AppModel
    }

    /// An app with a Google sign-in account (id 1, its refresh token in the
    /// Keychain) and a password account (id 2).
    ///
    /// - Returns: The rig, with the initial state loaded.
    private func makeRig() async -> Rig {
        let service: FakeMailService = FakeMailService()
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        keychain.log = service
        service.addAccount(id: 1, email: email, displayName: "Gleb", auth: .google, usesLabels: true)
        service.addAccount(id: 2, email: "me@example.org")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        try? keychain.write(service: SecretStore.keychainService, account: email, password: oldToken)
        try? keychain.write(service: SecretStore.keychainService, account: "me@example.org", password: "pw")
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let model: AppModel = AppModel(service: service, secrets: secrets, searchDebounce: .zero)
        await model.loadInitialState()
        return Rig(service: service, keychain: keychain, model: model)
    }

    /// Open "Sign in again" for an account.
    ///
    /// - Parameters:
    ///   - rig: The rig.
    ///   - accountID: The account.
    /// - Returns: The onboarding model.
    private func fix(_ rig: Rig, _ accountID: Int64) throws -> OnboardingModel {
        rig.model.beginSignInFix(for: accountID)
        return try XCTUnwrap(rig.model.onboarding)
    }

    /// The core and Keychain steps made since a point in the call log.
    ///
    /// - Parameters:
    ///   - rig: The rig.
    ///   - count: The length of the call log at that point.
    /// - Returns: The later steps among sign-in, check, Keychain, account update, push and sync.
    private func steps(_ rig: Rig, since count: Int) -> [String] {
        rig.service.calls.dropFirst(count).filter {
            ["signInWithGoogle", "checkLogin", "keychain", "addAccount", "startPush", "sync"].contains($0)
        }
    }

    /// The Keychain's secret for the Google account.
    ///
    /// - Parameter rig: The rig.
    /// - Returns: The secret, if any.
    private func storedSecret(_ rig: Rig) -> String? {
        rig.keychain.read(service: SecretStore.keychainService, account: email)
    }

    /// How the core says the Google account signs in.
    ///
    /// - Parameter rig: The rig.
    /// - Returns: The sign-in method.
    private func storedAuth(_ rig: Rig) -> AuthMethod? {
        (try? rig.service.accounts())?.first { $0.id == 1 }?.auth
    }

    // MARK: Where it is offered

    /// The button is offered only when fixing an account that signs in with Google.
    func testOfferedOnlyWhenFixingAGoogleAccount() async throws {
        let rig: Rig = await makeRig()

        let google: OnboardingModel = try fix(rig, 1)
        XCTAssertEqual(google.step, .google)
        XCTAssertTrue(google.canSwitchToAppPassword)
        XCTAssertFalse(google.switchingToAppPassword)

        rig.model.onboardingClosed()
        let password: OnboardingModel = try fix(rig, 2)
        XCTAssertEqual(password.step, .form)
        XCTAssertFalse(password.canSwitchToAppPassword)
        password.useAppPasswordInstead()
        XCTAssertFalse(password.switchingToAppPassword)
        XCTAssertEqual(password.title, "Sign in again")
        XCTAssertEqual(password.connectTitle, "Connect")

        rig.model.onboardingClosed()
        rig.model.beginOnboarding()
        let adding: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        XCTAssertFalse(adding.canSwitchToAppPassword)
        adding.choose(.gmail)
        XCTAssertFalse(adding.canSwitchToAppPassword)
        adding.useAppPasswordInstead()
        XCTAssertFalse(adding.switchingToAppPassword)
        XCTAssertEqual(adding.title, "Gmail account")
        XCTAssertEqual(adding.connectTitle, "Connect")
    }

    // MARK: The form

    /// The switch form's texts, word for word, and the way back to the Google step.
    func testOpeningTheFormAndGoingBack() async throws {
        let rig: Rig = await makeRig()
        let onboarding: OnboardingModel = try fix(rig, 1)
        XCTAssertEqual(onboarding.title, "Sign in again")
        XCTAssertEqual(OnboardingModel.useAppPasswordTitle, "Use an app password instead")
        XCTAssertEqual(OnboardingModel.useGoogleSignInTitle, "Use Google sign-in instead")
        let before: Int = rig.service.calls.count

        onboarding.useAppPasswordInstead()

        XCTAssertTrue(onboarding.switchingToAppPassword)
        XCTAssertEqual(onboarding.step, .form)
        XCTAssertTrue(onboarding.usesGmailGuide)
        XCTAssertEqual(onboarding.title, "Switch to an app password")
        XCTAssertEqual(
            onboarding.subtitle,
            "Your mail and search index stay on this Mac as they are. Only the way Rimu signs in to Gmail changes.")
        XCTAssertEqual(onboarding.connectTitle, "Switch")
        XCTAssertEqual(onboarding.passwordLabel, "App password")
        XCTAssertEqual(onboarding.connectBlocker, "Enter the app password.")
        XCTAssertEqual(onboarding.name, "Gleb")
        onboarding.setEmail("other@gmail.com")
        XCTAssertEqual(onboarding.email, email, "the address is locked")
        onboarding.password = spaced
        XCTAssertNil(onboarding.connectBlocker)
        onboarding.back()
        XCTAssertEqual(onboarding.step, .form, "there is no welcome screen to go back to")

        onboarding.useGoogleSignInInstead()

        XCTAssertFalse(onboarding.switchingToAppPassword)
        XCTAssertEqual(onboarding.step, .google)
        XCTAssertEqual(onboarding.password, "", "the typed password is cleared")
        XCTAssertEqual(onboarding.title, "Sign in again")
        XCTAssertEqual(onboarding.connectTitle, "Connect")
        XCTAssertTrue(onboarding.canSwitchToAppPassword)
        XCTAssertNil(onboarding.googleBlocker)
        XCTAssertEqual(steps(rig, since: before), [], "looking at the form changes nothing")
        XCTAssertEqual(storedSecret(rig), oldToken)

        onboarding.useAppPasswordInstead()
        XCTAssertEqual(onboarding.password, "")
        XCTAssertEqual(onboarding.title, "Switch to an app password")
    }

    // MARK: Switch

    /// Switch checks the app password, stores it, then updates the same
    /// account, and hands over like a fixed sign-in: push restarts, no first sync.
    func testSwitchKeepsTheAccountAndChangesTheSignIn() async throws {
        let rig: Rig = await makeRig()
        let onboarding: OnboardingModel = try fix(rig, 1)
        onboarding.useAppPasswordInstead()
        onboarding.password = spaced
        let before: Int = rig.service.calls.count

        let id: Int64? = await onboarding.connect()

        XCTAssertEqual(id, 1, "the same account")
        XCTAssertEqual(steps(rig, since: before), ["checkLogin", "keychain", "addAccount", "startPush", "sync"])
        // Before this test asks the fake anything itself, on the main thread.
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
        XCTAssertEqual(rig.service.checkedAuth, [.password])
        XCTAssertEqual(rig.service.checkedServers, [FakeMailService.googleServerInfo])
        XCTAssertEqual(rig.service.checkedUsernames, [email])
        XCTAssertTrue(rig.service.receivedPasswords.contains(joined), "sent without its spaces")
        XCTAssertFalse(rig.service.receivedPasswords.contains(spaced))
        XCTAssertEqual(storedSecret(rig), joined, "the refresh token is replaced")
        XCTAssertEqual(storedAuth(rig), .password)
        XCTAssertEqual(try rig.service.accounts().count, 2, "no account is added")
        XCTAssertEqual(rig.service.addedServers, [FakeMailService.googleServerInfo])
        XCTAssertEqual(rig.service.addedUsernames, [email])
        XCTAssertEqual(onboarding.phase, .added(accountID: 1))
        XCTAssertEqual(onboarding.password, "")
        XCTAssertNil(rig.model.firstSync, "no first-sync banner: nothing is downloaded again")
        XCTAssertEqual(rig.service.syncPasswords[1], joined, "sync reconnects with the app password")
        let account: AccountInfo = try XCTUnwrap(rig.model.sidebar.accounts.first { $0.id == 1 })
        XCTAssertEqual(AccountText.subtitle(of: account), "gleb@gmail.com · Gmail · app password")
    }

    /// A refused password changes nothing: the refresh token stays, the
    /// account still signs in with Google, and the Google refusal texts show.
    func testRefusedPasswordLeavesEverythingAsItWas() async throws {
        let rig: Rig = await makeRig()
        rig.service.failLogin(with: RimuError.Login(message: "AUTHENTICATIONFAILED"))
        let onboarding: OnboardingModel = try fix(rig, 1)
        onboarding.useAppPasswordInstead()
        let before: Int = rig.service.calls.count

        onboarding.password = "my normal pass"
        await onboarding.connect()

        XCTAssertEqual(onboarding.phase, .failed(.googlePassword(looksLikeAppPassword: false)))
        XCTAssertEqual(steps(rig, since: before), ["checkLogin"])
        XCTAssertEqual(storedSecret(rig), oldToken)
        XCTAssertEqual(storedAuth(rig), .google)
        XCTAssertTrue(onboarding.switchingToAppPassword, "the form stays for another try")

        onboarding.password = spaced
        await onboarding.connect()

        XCTAssertEqual(onboarding.phase, .failed(.googlePassword(looksLikeAppPassword: true)))
        XCTAssertEqual(steps(rig, since: before), ["checkLogin", "checkLogin"])
        XCTAssertEqual(storedSecret(rig), oldToken)
        XCTAssertEqual(storedAuth(rig), .google)
    }

    /// A Keychain that refuses the write leaves the account as it was.
    func testKeychainFailureLeavesTheAccountAsItWas() async throws {
        let rig: Rig = await makeRig()
        let onboarding: OnboardingModel = try fix(rig, 1)
        onboarding.useAppPasswordInstead()
        onboarding.password = spaced
        rig.keychain.failure = OnboardingPaletteLiveTests.KeychainFailure()
        let before: Int = rig.service.calls.count

        await onboarding.connect()

        guard case .failed(.keychain) = onboarding.phase else {
            return XCTFail("expected a Keychain failure, got \(onboarding.phase)")
        }
        XCTAssertEqual(steps(rig, since: before), ["checkLogin", "keychain"])
        XCTAssertEqual(storedSecret(rig), oldToken)
        XCTAssertEqual(storedAuth(rig), .google)
    }

    /// When the account cannot be updated after the Keychain write, the
    /// refresh token is put back and the error is shown.
    func testFailedAccountUpdatePutsTheOldSecretBack() async throws {
        let rig: Rig = await makeRig()
        rig.service.failAddAccount(with: RimuError.Storage(message: "disk full"))
        let onboarding: OnboardingModel = try fix(rig, 1)
        onboarding.useAppPasswordInstead()
        onboarding.password = spaced
        let before: Int = rig.service.calls.count

        let id: Int64? = await onboarding.connect()

        XCTAssertNil(id)
        XCTAssertEqual(onboarding.phase, .failed(.other("disk full")))
        XCTAssertEqual(steps(rig, since: before), ["checkLogin", "keychain", "addAccount", "keychain"], "written, then put back")
        XCTAssertEqual(storedSecret(rig), oldToken)
        XCTAssertEqual(storedAuth(rig), .google)
        XCTAssertFalse(String(describing: onboarding.phase).contains(oldToken))
        XCTAssertFalse(String(describing: onboarding.phase).contains(joined))
    }

    /// Fixing a password account whose update fails writes the Keychain once: only a switch puts a secret back.
    func testOnlyASwitchPutsASecretBack() async throws {
        let rig: Rig = await makeRig()
        rig.service.failAddAccount(with: RimuError.Storage(message: "disk full"))
        let onboarding: OnboardingModel = try fix(rig, 2)
        await onboarding.hostingTask?.value
        await onboarding.guessTask?.value
        onboarding.password = "new"
        let before: Int = rig.service.calls.count

        await onboarding.connect()

        XCTAssertEqual(steps(rig, since: before), ["checkLogin", "keychain", "addAccount"])
    }

    // MARK: Snapshot samples

    /// The two snapshot states open the Google step and the switch form for a sample account.
    func testSnapshotStates() async throws {
        let rig: Rig = await makeRig()
        let before: Int = rig.service.calls.count

        OnboardingSnapshotSample.show(.googleFix, in: rig.model)
        let google: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        XCTAssertEqual(google.step, .google)
        XCTAssertEqual(google.title, "Sign in again")
        XCTAssertTrue(google.canSwitchToAppPassword)

        OnboardingSnapshotSample.show(.switchAppPassword, in: rig.model)
        let switching: OnboardingModel = try XCTUnwrap(rig.model.onboarding)
        XCTAssertEqual(switching.step, .form)
        XCTAssertEqual(switching.title, "Switch to an app password")
        XCTAssertEqual(switching.connectTitle, "Switch")
        XCTAssertNil(switching.connectBlocker)
        XCTAssertEqual(steps(rig, since: before), [], "nothing is connected or stored")
    }
}
