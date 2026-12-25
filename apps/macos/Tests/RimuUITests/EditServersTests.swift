import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// "Edit servers…" (Figma "Edit servers"): which accounts offer it, what the
/// form starts with, and what Save and Cancel do.
@MainActor
final class EditServersTests: XCTestCase {
    /// The servers the account has before editing.
    private let stored: ServerInfo = ServerInfo(
        imapHost: "mail.example.org", imapPort: 1993, smtpHost: "out.example.org", smtpPort: 587, imapSecurity: .startTls)

    /// A fake core and keychain holding a password account, and the form on it.
    private struct Rig {
        /// The fake core.
        let service: FakeMailService
        /// The fake keychain.
        let keychain: OnboardingPaletteLiveTests.FakeKeychain
        /// The form.
        let model: OnboardingModel
    }

    /// An account.
    ///
    /// - Parameters:
    ///   - auth: How it signs in.
    ///   - usesLabels: Whether it is Gmail.
    /// - Returns: The account.
    private func account(auth: AuthMethod = .password, usesLabels: Bool = false) -> AccountInfo {
        AccountInfo(
            id: 1, email: "gleb@example.org", username: "gleb", displayName: "Gleb", label: "Personal", signature: "",
            canSync: true, auth: auth, usesLabels: usesLabels, addresses: [])
    }

    /// The form on the account's servers, once it is filled in.
    ///
    /// - Parameters:
    ///   - saved: The saved password, if any.
    ///   - editsServers: Whether the servers are edited (else the sign-in is fixed).
    /// - Returns: The rig.
    private func makeRig(saved: String? = "old", editsServers: Bool = true) async throws -> Rig {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@example.org", username: "gleb")
        service.setAccountServers(stored, for: 1)
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        if let saved {
            try keychain.write(service: SecretStore.keychainService, account: "gleb@example.org", password: saved)
        }
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) })
        let model: OnboardingModel = OnboardingModel(
            fixing: account(), editsServers: editsServers, service: service, secrets: secrets, opener: NoURLOpener())
        await model.savedPasswordTask?.value
        await model.hostingTask?.value
        await model.guessTask?.value
        return Rig(service: service, keychain: keychain, model: model)
    }

    /// The saved password.
    ///
    /// - Parameter rig: The rig.
    /// - Returns: The password in the keychain.
    private func savedPassword(_ rig: Rig) -> String? {
        rig.keychain.read(service: SecretStore.keychainService, account: "gleb@example.org")
    }

    /// Only password accounts that are not Gmail have servers to edit.
    func testWhichAccountsOfferIt() {
        XCTAssertTrue(OnboardingModel.canEditServers(of: account()))
        XCTAssertFalse(OnboardingModel.canEditServers(of: account(usesLabels: true)))
        XCTAssertFalse(OnboardingModel.canEditServers(of: account(auth: .google, usesLabels: true)))
        XCTAssertFalse(OnboardingModel.canEditServers(of: account(auth: .microsoft)))
    }

    /// The form shows the account's own servers and names the account.
    func testTheFormStartsWithTheAccount() async throws {
        let model: OnboardingModel = try await makeRig().model
        XCTAssertEqual(model.step, .form)
        XCTAssertEqual(model.servers, stored)
        XCTAssertEqual(model.username, "gleb")
        XCTAssertEqual(model.title, "Edit servers")
        XCTAssertEqual(model.subtitle, "Personal · gleb@example.org")
        XCTAssertEqual(model.connectTitle, "Save")
        XCTAssertEqual(model.initialFocus, .imapHost)
        XCTAssertTrue(model.keepsSavedPassword)
        XCTAssertTrue(model.canConnect, "an empty password field keeps the saved one")
    }

    /// Save checks the saved password on the new servers, then updates the account.
    func testSaveKeepsThePassword() async throws {
        let rig: Rig = try await makeRig()
        rig.model.imapHost = "new.example.org"
        let id: Int64? = await rig.model.connect()
        XCTAssertEqual(id, 1)
        XCTAssertEqual(rig.service.receivedPasswords, ["old"])
        XCTAssertEqual(rig.service.checkedServers.map(\.imapHost), ["new.example.org"])
        XCTAssertEqual(rig.service.addedServers.map(\.imapHost), ["new.example.org"])
        XCTAssertEqual(rig.service.addedServers.map(\.imapPort), [1993])
        XCTAssertEqual(rig.service.checkedServers.map(\.imapSecurity), [.startTls])
        XCTAssertEqual(rig.service.addedServers.map(\.imapSecurity), [.startTls], "the account keeps STARTTLS")
        XCTAssertTrue(rig.service.serverSearches.addresses.isEmpty, "nothing is looked up")
        XCTAssertEqual(savedPassword(rig), "old")
        XCTAssertTrue(rig.model.isFinished)
    }

    /// A typed password replaces the saved one.
    func testSaveWithANewPassword() async throws {
        let rig: Rig = try await makeRig()
        rig.model.password = "new"
        _ = await rig.model.connect()
        XCTAssertEqual(rig.service.receivedPasswords, ["new"])
        XCTAssertEqual(savedPassword(rig), "new")
    }

    /// Without a saved password one must be typed.
    func testWithoutASavedPassword() async throws {
        let rig: Rig = try await makeRig(saved: nil)
        XCTAssertFalse(rig.model.keepsSavedPassword)
        XCTAssertEqual(rig.model.connectBlocker, "Enter the password.")
    }

    /// A refused login changes nothing.
    func testARefusedLoginChangesNothing() async throws {
        let rig: Rig = try await makeRig()
        rig.service.failLogin(with: RimuError.Login(message: "no"))
        rig.model.password = "wrong"
        let id: Int64? = await rig.model.connect()
        XCTAssertNil(id)
        XCTAssertTrue(rig.service.addedServers.isEmpty)
        XCTAssertEqual(savedPassword(rig), "old")
        XCTAssertFalse(rig.model.isFinished)
    }

    /// When the account cannot be updated, the old password is put back.
    func testAFailedUpdatePutsThePasswordBack() async throws {
        let rig: Rig = try await makeRig()
        rig.service.failAddAccount(with: RimuError.Storage(message: "The disk is full."))
        rig.model.password = "new"
        _ = await rig.model.connect()
        XCTAssertEqual(savedPassword(rig), "old")
        guard case .failed(let error) = rig.model.phase else {
            return XCTFail("\(rig.model.phase)")
        }
        XCTAssertEqual(rig.model.failureText(error), "The disk is full.")
    }

    /// Cancel closes the window, and a check that still runs changes nothing.
    func testCancelDuringTheCheck() async throws {
        let rig: Rig = try await makeRig()
        rig.model.cancelEditingServers()
        XCTAssertTrue(rig.model.isFinished)
        let id: Int64? = await rig.model.finish(secret: "new", auth: .password, servers: stored)
        XCTAssertNil(id)
        XCTAssertTrue(rig.service.addedServers.isEmpty)
        XCTAssertEqual(savedPassword(rig), "old")
    }

    /// Signing in again starts with the account's own servers too, not with a guess.
    func testSignInAgainKeepsTheServers() async throws {
        let model: OnboardingModel = try await makeRig(editsServers: false).model
        XCTAssertEqual(model.servers, stored)
        XCTAssertEqual(model.title, "Sign in again")
        XCTAssertEqual(model.connectBlocker, "Enter the password.")
    }
}
