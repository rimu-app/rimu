import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The account form's one-line fields and its Username field (Figma
/// "Onboarding · Manual IMAP" 15:1459, field 15:1494).
@MainActor
final class OnboardingFormTests: XCTestCase {
    // MARK: Cleaning

    /// Line breaks and tabs go anywhere in a value; a pasted password loses
    /// its outer whitespace; ports keep digits only.
    func testCleaning() {
        XCTAssertEqual(FormText.oneLine("imap.example.org\n"), "imap.example.org")
        XCTAssertEqual(FormText.oneLine("a\r\nb\tc"), "abc")
        XCTAssertEqual(FormText.oneLine("  keep  spaces "), "  keep  spaces ", "only used values are trimmed")
        XCTAssertEqual(FormText.password("  a b \r\n", previous: ""), "a b", "a paste is trimmed")
        XCTAssertEqual(FormText.password("secret\n", previous: ""), "secret")
        XCTAssertEqual(FormText.password("a ", previous: "a"), "a ", "typing a space keeps it")
        XCTAssertEqual(FormText.password("a b", previous: "a "), "a b")
        XCTAssertEqual(FormText.digits("99 3\n"), "993")
        XCTAssertEqual(FormText.used("  gleb@example.org "), "gleb@example.org")
    }

    // MARK: The model

    /// A fake core and keychain and an onboarding model on the "other" form.
    ///
    /// - Returns: The fake, the keychain and the model.
    private func makeForm() async -> (FakeMailService, OnboardingPaletteLiveTests.FakeKeychain, OnboardingModel) {
        let service: FakeMailService = FakeMailService()
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let model: OnboardingModel = OnboardingModel(service: service, secrets: secrets, opener: NoURLOpener())
        model.choose(.other)
        return (service, keychain, model)
    }

    /// Pasted values with line breaks are stored and sent as one clean line.
    func testPastedValuesAreCleaned() async {
        let (service, keychain, model) = await makeForm()
        model.setEmail("gleb@example.org\n")
        await model.guessTask?.value
        await model.hostingTask?.value
        XCTAssertEqual(model.email, "gleb@example.org")
        model.name = "Gleb\n"
        XCTAssertEqual(model.name, "Gleb")
        model.imapHost = "imap.example.org\n"
        XCTAssertEqual(model.imapHost, "imap.example.org")
        model.smtpHost = "smtp.example.org\r\n"
        model.imapPort = "993\n"
        XCTAssertEqual(model.imapPort, "993")
        model.password = "secret\n"
        XCTAssertEqual(model.password, "secret")
        XCTAssertNil(model.connectBlocker)

        _ = await model.connect()

        XCTAssertEqual(service.receivedPasswords, ["secret"])
        XCTAssertEqual(keychain.read(service: SecretStore.keychainService, account: "gleb@example.org"), "secret")
        XCTAssertEqual(service.checkedServers.first?.smtpHost, "smtp.example.org")
    }

    /// The user name follows the address until edited, then keeps the
    /// user's value; clearing it follows the address again.
    func testUsernameFollowsTheAddressUntilEdited() async {
        let (_, _, model) = await makeForm()
        model.setEmail("gleb@example.org")
        XCTAssertEqual(model.username, "gleb@example.org")
        XCTAssertFalse(model.usernameEdited)
        model.setUsername("gleb\n")
        XCTAssertEqual(model.username, "gleb")
        XCTAssertTrue(model.usernameEdited)
        model.setEmail("gleb@other.org")
        XCTAssertEqual(model.username, "gleb", "an edited user name sticks")
        model.setUsername("")
        XCTAssertFalse(model.usernameEdited)
        XCTAssertEqual(model.username, "gleb@other.org", "cleared: it follows the address again")
    }

    /// checkLogin and addAccount receive the edited user name; the Keychain key stays the address.
    func testEditedUsernameIsUsed() async {
        let (service, keychain, model) = await makeForm()
        model.setEmail("gleb@example.org")
        await model.guessTask?.value
        await model.hostingTask?.value
        model.setUsername(" gleb ")
        model.password = "pw"
        _ = await model.connect()
        XCTAssertEqual(service.checkedUsernames, ["gleb"])
        XCTAssertEqual(service.addedUsernames, ["gleb"])
        XCTAssertEqual(keychain.read(service: SecretStore.keychainService, account: "gleb@example.org"), "pw")
    }

    /// Google sign-in always uses the address as the user name.
    func testGoogleUsesTheAddress() async throws {
        let (service, _, model) = await makeForm()
        model.setEmail("gleb@gmail.com")
        model.setUsername("someone-else")
        _ = await model.finish(secret: "token", auth: .google, servers: service.googleServers())
        XCTAssertEqual(service.checkedUsernames, ["gleb@gmail.com"])
        XCTAssertEqual(service.addedUsernames, ["gleb@gmail.com"])
    }

    /// Signing in again prefills the account's stored user name, which can be edited and saved.
    func testFixPrefillsTheStoredUsername() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@example.org", username: "gleb")
        let account: AccountInfo = (try? service.accounts().first) ?? AccountInfo(
            id: 1, email: "gleb@example.org", username: "gleb", displayName: "", signature: "", canSync: true, auth: .password,
            usesLabels: false, addresses: [])
        let model: OnboardingModel = OnboardingModel(
            fixing: account, service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
                writer: { _, _, _ in }, keychain: { _, _ in nil }),
            opener: NoURLOpener())
        XCTAssertEqual(model.username, "gleb")
        XCTAssertTrue(model.usernameEdited)
        model.setUsername("gleb2")
        model.password = "pw"
        await model.guessTask?.value
        await model.hostingTask?.value
        _ = await model.connect()
        XCTAssertEqual(service.addedUsernames, ["gleb2"])
        XCTAssertEqual(try? service.accounts().first?.username, "gleb2", "saved through addAccount's update path")
    }
}
