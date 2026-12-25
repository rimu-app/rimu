import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Backup, import and recovery over the real core, in temporary data
/// directories. No server is reached and the Keychain is not touched.
@MainActor
final class RealCoreBackupTests: XCTestCase {
    /// The folder of the test's data directories and files.
    private var folder: URL!

    /// Create the folder.
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Remove the folder.
    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// Open the core in a data directory that this test had open before.
    ///
    /// The short jobs a core starts when it opens may hold the directory for
    /// a moment after the service is gone, so one in use is tried again.
    ///
    /// - Parameter directory: The directory.
    /// - Returns: The service.
    nonisolated private static func open(_ directory: URL) throws -> RimuMailService {
        let end: Date = Date().addingTimeInterval(10)
        while true {
            do {
                return try RimuMailService.open(dataDirectory: directory, semantic: false)
            } catch OpenError.InUse where Date() < end {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// Fill a new data directory with an account (unreachable servers), a
    /// template and a saved search, and close it.
    ///
    /// - Parameter name: The directory's name.
    /// - Returns: The directory.
    private func makeDirectory(_ name: String) throws -> URL {
        let directory: URL = folder.appendingPathComponent(name, isDirectory: true)
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        _ = try service.addAccount(
            email: "me@example.com", username: "me@example.com", displayName: "Me",
            servers: ServerInfo(imapHost: "imap.invalid", imapPort: 993, smtpHost: "smtp.invalid", smtpPort: 465),
            auth: .password)
        _ = try service.saveTemplate(id: nil, name: "Thanks", subject: "", markdown: "Many thanks", files: [])
        return directory
    }

    /// A model over an open core that keeps nothing in the Keychain.
    ///
    /// - Parameters:
    ///   - service: The core.
    ///   - directory: Its data directory.
    /// - Returns: The model.
    private func makeModel(_ service: MailService, _ directory: URL) -> AppModel {
        AppModel(service: service, secrets: SecretStore(dataDirectory: directory, writer: { _, _, _ in }, keychain: { _, _ in nil }))
    }

    /// A damaged database is told apart, and Restore brings the app up with
    /// the templates of the backup; the damaged file is kept.
    func testADamagedDatabaseIsRestored() async throws {
        let directory: URL = try makeDirectory("damaged")
        do {
            let service: RimuMailService = try Self.open(directory)
            XCTAssertNil(service.lastAutomaticBackup())
            // An import makes an automatic backup first: here of the directory itself.
            let file: String = folder.appendingPathComponent("own.rimubackup").path
            _ = try service.exportBackup(to: file)
            _ = try service.importBackup(from: file)
            XCTAssertNotNil(service.lastAutomaticBackup())
        }
        let database: URL = directory.appendingPathComponent("store/rimu.db")
        try Data(repeating: 1, count: 20_000).write(to: database)
        // The log would put pages right again.
        try Data(repeating: 1, count: 4096).write(to: directory.appendingPathComponent("store/rimu.db-wal"))

        XCTAssertThrowsError(try Self.open(directory)) { error in
            guard case .Damaged? = error as? OpenError else {
                return XCTFail("\(error)")
            }
        }
        var steps: LaunchSteps = .live
        steps.prepare = { .directory(DataDirectory(url: directory)) }
        steps.open = { try Self.open($0) }
        steps.makeModel = { [self] service, directory in
            makeModel(service, directory.url)
        }
        // Shown, but not synced: nothing here uses the network.
        steps.start = { await $0.loadInitialState() }
        let launcher: AppLauncher = AppLauncher(steps: steps)
        await launcher.launch()
        guard case .damaged(let backup) = launcher.problem else {
            return XCTFail("\(launcher.state)")
        }
        XCTAssertNotNil(backup, "the window can name the backup's time")
        await launcher.restore()
        let model: AppModel = try XCTUnwrap(launcher.model)
        XCTAssertEqual(model.templates.templates.map(\.name), ["Thanks"])
        XCTAssertEqual(model.sidebar.accounts.map(\.email), ["me@example.com"])
        XCTAssertNil(model.heldMessagesBanner)
        XCTAssertFalse(
            try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("damaged").path).isEmpty)
    }

    /// An export of one directory, imported into another through the
    /// dialog, brings its template and its account, which has no servers
    /// until the user signs in: the form shows the file's.
    func testExportAndImportIntoAnotherDirectory() async throws {
        let first: URL = try makeDirectory("first")
        let file: URL = folder.appendingPathComponent("mine.rimubackup")
        let panels: BackupPanels = BackupPanels(chooseFile: { file }, chooseSaveLocation: { _ in file })
        await makeModel(try Self.open(first), first).exportBackup(panels: panels)

        let second: URL = folder.appendingPathComponent("second", isDirectory: true)
        let service: RimuMailService = try RimuMailService.open(dataDirectory: second, semantic: false)
        let model: AppModel = makeModel(service, second)
        await model.loadInitialState()
        await model.chooseBackupToImport(panels: panels)
        XCTAssertNil(model.backup.failure)
        XCTAssertEqual(model.backup.importRequest?.contents.counts.templates, 1)
        await model.confirmBackupImport()
        XCTAssertNil(model.backup.failure)
        XCTAssertEqual(model.templates.templates.map(\.name), ["Thanks"])
        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first)
        XCTAssertFalse(account.canSync, "the file's servers are not stored")
        XCTAssertEqual(model.onboarding?.fixingAccountID, account.id)
        XCTAssertEqual(model.onboarding?.imapHost, "imap.invalid")

        // Another kind of file is refused with its reason.
        try Data("something else".utf8).write(to: file)
        await model.chooseBackupToImport(panels: panels)
        XCTAssertEqual(model.backup.failure?.detail, "It isn't a Rimu backup.")
    }
}
