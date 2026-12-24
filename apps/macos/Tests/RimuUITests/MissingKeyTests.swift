import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The next steps when a key or certificate is missing (Figma "Missing
/// key"): what the buttons do and that the open message is read again.
@MainActor
final class MissingKeyTests: XCTestCase {
    /// The sender of the open message.
    private let sender: String = "anna@petrova.studio"
    /// A directory for the "key files".
    private var directory: URL = URL(fileURLWithPath: "/")

    /// Make a temporary directory.
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-missing-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Remove the temporary directory.
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// An app with one message open.
    ///
    /// - Parameters:
    ///   - signing: What its signature says.
    ///   - encryption: What became of opening it.
    ///   - opened: Counts how often Keychain Access was opened.
    /// - Returns: The fake and the model.
    private func makeApp(
        signing: SigningStatus? = nil, encryption: EncryptionStatus? = nil, opened: LockedBox<Int> = LockedBox(0)
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        setDetails(signing: signing, encryption: encryption, in: service)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openKeychainAccess: { opened.update { $0 += 1 } }),
            pgpKeys: PgpKeyStore.files(dataDirectory: directory)
        )
        await model.loadInitialState()
        await model.open(1)
        return (service, model)
    }

    /// Change what the core says about the message.
    ///
    /// - Parameters:
    ///   - signing: What its signature says.
    ///   - encryption: What became of opening it.
    ///   - service: The fake.
    private func setDetails(signing: SigningStatus?, encryption: EncryptionStatus? = nil, in service: FakeMailService) {
        var details: MessageDetailsInfo = MessageDetailsInfo(
            from: [Person(name: "Anna Petrova", email: sender)], to: [], cc: [], subject: "Invoice", attachments: [],
            mailboxId: 10)
        details.signing = signing
        details.encryption = encryption
        service.setDetails(details, for: 1)
    }

    /// Panels that choose a file.
    ///
    /// - Parameter contents: The file's text; `nil` for a cancelled panel.
    /// - Returns: The panels.
    private func panels(_ contents: String?) throws -> KeyPanels {
        let url: URL = directory.appendingPathComponent("anna.asc")
        if let contents {
            try Data(contents.utf8).write(to: url)
        }
        return KeyPanels(chooseFile: { contents == nil ? nil : url }, chooseSaveLocation: { _ in nil })
    }

    /// Adding the sender's key checks the signature again, with the popover still open.
    func testAddingTheSendersKeyShowsTheSignature() async throws {
        let (service, model) = await makeApp(signing: .noKey(from: sender))
        model.reader.toggleSigning(for: 1)
        let valid: SigningStatus = .pgpValid(signer: sender, keyId: "41C7D0B39E158F2A", keyFrom: .file)
        setDetails(signing: valid, in: service)

        await model.addSenderKey(for: sender, signing: 1, in: model.reader, panels: try panels("public:\(sender)"))
        XCTAssertEqual(service.encryptionStore.senderKeyAddresses, [sender])
        XCTAssertEqual(model.reader.details?.signing, valid)
        XCTAssertEqual(model.reader.signingPopover, 1)
        XCTAssertNil(model.notice)
    }

    /// A key that did not make this signature is kept, and the user is told.
    func testAKeyThatDidNotSignTheMessage() async throws {
        let (service, model) = await makeApp(signing: .noKey(from: sender))
        await model.addSenderKey(for: sender, signing: 1, in: model.reader, panels: try panels("public:\(sender)"))
        XCTAssertEqual(service.encryptionStore.senderKeyAddresses, [sender])
        XCTAssertEqual(model.notice, "This message was signed with another key")
    }

    /// Other files are refused in words, and a cancelled panel does nothing.
    func testOtherFilesAreRefused() async throws {
        let (service, model) = await makeApp(signing: .noKey(from: sender))
        await model.addSenderKey(for: sender, signing: 1, in: model.reader, panels: try panels(nil))
        XCTAssertNil(model.notice)
        await model.addSenderKey(for: sender, signing: 1, in: model.reader, panels: try panels("hello"))
        XCTAssertEqual(model.notice, "Not a PGP public key")
        await model.addSenderKey(for: sender, signing: 1, in: model.reader, panels: try panels("public:x@y.example"))
        XCTAssertEqual(model.notice, "Not a key for anna@petrova.studio")
        XCTAssertEqual(service.encryptionStore.senderKeyAddresses, [])
    }

    /// Keychain Access opens, and coming back reads the message again, once.
    func testComingBackFromKeychainAccessReadsTheMessageAgain() async {
        let opened: LockedBox<Int> = LockedBox(0)
        let (service, model) = await makeApp(
            encryption: .noKey(kind: .smime, address: "gleb@work.example"), opened: opened)
        setDetails(signing: nil, encryption: .openedSmime(issuer: "Sectigo"), in: service)
        await model.returnedToApp()
        XCTAssertNotEqual(model.reader.details?.encryption, .openedSmime(issuer: "Sectigo"), "nothing was asked for")

        model.follow(.openKeychainAccess)
        XCTAssertEqual(opened.value, 1)
        await model.returnedToApp()
        XCTAssertEqual(model.reader.details?.encryption, .openedSmime(issuer: "Sectigo"))
        XCTAssertFalse(model.encryption.awaitsCertificate)
    }

    /// Importing the account's key opens the message on screen.
    func testImportingAKeyOpensTheMessageOnScreen() async throws {
        let (service, model) = await makeApp(encryption: .noKey(kind: .pgp, address: "gleb@work.example"))
        setDetails(signing: nil, encryption: .openedPgp(keyId: "41C7D0B39E158F2A"), in: service)
        await model.importPgpKey(for: 1, panels: try panels("key:41C7D0B39E158F2A"))
        XCTAssertEqual(model.reader.details?.encryption, .openedPgp(keyId: "41C7D0B39E158F2A"))
    }
}
