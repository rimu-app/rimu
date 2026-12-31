import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The "Export…" menu of the "PGP key" row and the Export private key dialog.
@MainActor
final class PgpKeyExportTests: XCTestCase {
    /// A temporary directory, removed after each test.
    private var directory: URL!

    /// Create the temporary directory.
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Remove the temporary directory.
    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// An app whose account 1 has a key, saving to a file of the test's.
    ///
    /// - Parameter file: Where the save panel points; `nil` for Cancel.
    /// - Returns: The fake and the model.
    private func makeApp(saving file: URL?) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = AppModel(
            service: service, secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero, undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openSettings: {}),
            pgpKeys: PgpKeyStore.files(dataDirectory: directory))
        await model.loadInitialState()
        await model.prepareEncryption()
        await model.generatePgpKey(for: 1)
        model.encryption.panels = KeyPanels(chooseFile: { nil }, chooseSaveLocation: { _ in file })
        return (service, model)
    }

    /// The menu has both halves; "Private Key…" opens the dialog.
    func testTheMenu() async {
        let (_, model) = await makeApp(saving: nil)
        let menu: GeneralMenu = .exportPgpKey(accountID: 1)
        XCTAssertEqual(model.generalMenuRows(menu).map(\.title), ["Public Key…", "Private Key…"])
        model.toggleGeneralMenu(menu)
        model.chooseGeneralMenuRow(1)
        XCTAssertEqual(model.encryption.exportForm?.accountID, 1)
        model.cancelPgpExport()
        XCTAssertNil(model.encryption.exportForm)
    }

    /// Export needs the same passphrase twice; a difference is said once both are typed.
    func testTheForm() {
        var form: PgpExportForm = PgpExportForm(accountID: 1)
        XCTAssertFalse(form.canExport)
        form.passphrase = "correct horse"
        XCTAssertFalse(form.canExport)
        XCTAssertFalse(form.showsMismatch)
        form.repeated = "correct"
        XCTAssertTrue(form.showsMismatch)
        XCTAssertFalse(form.canExport)
        form.repeated = "correct horse"
        XCTAssertFalse(form.showsMismatch)
        XCTAssertTrue(form.canExport)
        // The same letter in two forms is not the same passphrase.
        form.passphrase = "caf\u{E9}"
        form.repeated = "cafe\u{301}"
        XCTAssertFalse(form.canExport)
        XCTAssertTrue(form.showsMismatch)
    }

    /// The file is written locked, readable by this user only, and the dialog closes.
    func testExportWritesTheLockedKey() async throws {
        let file: URL = directory.appendingPathComponent("key.asc")
        let (service, model) = await makeApp(saving: file)
        model.exportPgpKey(.privateKey, of: 1)
        model.encryption.exportForm?.passphrase = "correct horse"
        await model.submitPgpExport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "not before it is repeated")
        model.encryption.exportForm?.repeated = "correct horse"
        await model.submitPgpExport()
        XCTAssertNil(model.encryption.exportForm)
        XCTAssertEqual(service.outgoingEncryptionStore.exportPassphrase(of: 1), "correct horse")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("PRIVATE KEY"))
        let attributes: [FileAttributeKey: Any] = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    /// An older file of the same name, open to others, is closed to them too.
    func testExportOverAnExistingFileIsPrivate() async throws {
        let file: URL = directory.appendingPathComponent("key.asc")
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let (_, model) = await makeApp(saving: file)
        model.exportPgpKey(.privateKey, of: 1)
        model.encryption.exportForm?.passphrase = "x"
        model.encryption.exportForm?.repeated = "x"
        await model.submitPgpExport()
        let attributes: [FileAttributeKey: Any] = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    /// Without a place to save, the dialog stays with what was typed.
    func testCancelInThePanelKeepsTheDialog() async {
        let (service, model) = await makeApp(saving: nil)
        model.exportPgpKey(.privateKey, of: 1)
        model.encryption.exportForm?.passphrase = "x"
        model.encryption.exportForm?.repeated = "x"
        await model.submitPgpExport()
        XCTAssertEqual(model.encryption.exportForm?.passphrase, "x")
        XCTAssertNil(service.outgoingEncryptionStore.exportPassphrase(of: 1))
    }
}
