import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Which field of an add-account screen has the cursor when the screen opens:
/// the first one that is empty and can be typed in.
@MainActor
final class OnboardingFocusTests: XCTestCase {
    /// An onboarding model on a fake core, at the welcome screen.
    ///
    /// - Returns: The model.
    private func makeModel() -> OnboardingModel {
        OnboardingModel(service: FakeMailService(), secrets: makeSecrets(), opener: NoURLOpener())
    }

    /// A secret store on a fake keychain.
    ///
    /// - Returns: The store.
    private func makeSecrets() -> SecretStore {
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        return SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
    }

    /// A model that fixes the sign-in of an account.
    ///
    /// - Parameters:
    ///   - auth: How the account signs in.
    ///   - displayName: Its display name.
    /// - Returns: The model.
    private func makeFixing(auth: AuthMethod, displayName: String) -> OnboardingModel {
        let account: AccountInfo = AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: displayName, label: "", signature: "",
            canSync: true, auth: auth, usesLabels: false, addresses: [])
        return OnboardingModel(fixing: account, service: FakeMailService(), secrets: makeSecrets(), opener: NoURLOpener())
    }

    /// Every provider's screen opens with the cursor in Name, the first field.
    func testANewAccountStartsInName() {
        for provider: OnboardingModel.Provider in [.gmail, .outlook, .other] {
            let model: OnboardingModel = makeModel()
            model.choose(provider)
            XCTAssertEqual(model.initialFocus, .name, "\(provider)")
        }
    }

    /// A screen opened again with the name filled in starts in the next empty
    /// field: the address, then, on the form only, the password.
    func testFilledFieldsAreSkipped() {
        for provider: OnboardingModel.Provider in [.gmail, .outlook, .other] {
            let model: OnboardingModel = makeModel()
            model.choose(provider)
            model.name = "Gleb"
            XCTAssertEqual(model.initialFocus, .email, "\(provider)")
            model.setEmail("gleb@example.org")
            XCTAssertEqual(model.initialFocus, provider == .outlook ? nil : .password, "\(provider)")
        }
    }

    /// A name of spaces only counts as empty.
    func testABlankNameIsEmpty() {
        let model: OnboardingModel = makeModel()
        model.choose(.other)
        model.name = "  "
        XCTAssertEqual(model.initialFocus, .name)
    }

    /// "Sign in again" has the address fixed: the password form starts in the
    /// password, the browser steps in no field; an account without a name
    /// starts in Name on each.
    func testSignInAgainSkipsTheFixedAddress() {
        XCTAssertEqual(makeFixing(auth: .password, displayName: "Gleb").initialFocus, .password)
        XCTAssertNil(makeFixing(auth: .google, displayName: "Gleb").initialFocus)
        XCTAssertNil(makeFixing(auth: .microsoft, displayName: "Gleb").initialFocus)
        for auth: AuthMethod in [.password, .google, .microsoft] {
            XCTAssertEqual(makeFixing(auth: auth, displayName: "").initialFocus, .name, "\(auth)")
        }
    }

    /// Name starts as an existing account's name, else the Mac user's, and
    /// the cursor then starts in the address.
    func testASuggestedNameIsFilledIn() {
        let named: AccountInfo = AccountInfo(
            id: 2, email: "work@example.com", username: "work@example.com", displayName: "Gleb V.", label: "", signature: "",
            canSync: true, auth: .password, usesLabels: false, addresses: [])
        let unnamed: AccountInfo = AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: " ", label: "", signature: "",
            canSync: true, auth: .password, usesLabels: false, addresses: [])
        XCTAssertEqual(SuggestedName.forNewAccount(accounts: [unnamed, named], userFullName: "Mac User"), "Gleb V.")
        XCTAssertEqual(SuggestedName.forNewAccount(accounts: [unnamed], userFullName: " Mac User\n"), "Mac User")
        XCTAssertEqual(SuggestedName.forNewAccount(accounts: [], userFullName: ""), "")

        for provider: OnboardingModel.Provider in [.gmail, .outlook, .other] {
            let model: OnboardingModel = OnboardingModel(
                service: FakeMailService(), secrets: makeSecrets(), opener: NoURLOpener(), suggestedName: "Mac User")
            model.choose(provider)
            XCTAssertEqual(model.name, "Mac User", "\(provider)")
            XCTAssertEqual(model.initialFocus, .email, "\(provider)")
        }
    }

    /// The screens without fields focus nothing.
    func testScreensWithoutFields() {
        XCTAssertNil(makeModel().initialFocus, "welcome")
    }
}
