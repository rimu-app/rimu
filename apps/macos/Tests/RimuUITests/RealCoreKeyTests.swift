import Foundation
import RimuCore
import SQLite3
import XCTest

@testable import RimuUI

/// The stored OpenPGP keys against the real core and the real file
/// store, in a temporary data directory: a key folder that cannot be
/// read never lets mail that should be signed be queued unsigned, and
/// the key shown and exported is the account's own when two accounts'
/// addresses are the same text to Swift. No mail is sent, no server is
/// reached and the Keychain is not touched.
@MainActor
final class RealCoreKeyTests: XCTestCase {
    /// A temporary data directory, removed after each test.
    private var directory: URL!

    /// Create the temporary directory.
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Give the key folder back its access and remove the temporary directory.
    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secretsFolder.path)
        try FileManager.default.removeItem(at: directory)
    }

    /// The `dev-secrets` folder of the data directory.
    private var secretsFolder: URL {
        directory.appendingPathComponent(SecretStore.devSecretsDirectory, isDirectory: true)
    }

    /// Add an account to the core; its servers are never reached.
    ///
    /// - Parameters:
    ///   - service: The core.
    ///   - email: The account's address.
    /// - Returns: The account id.
    private func addAccount(_ service: RimuMailService, _ email: String) throws -> Int64 {
        try service.addAccount(
            email: email, username: email, displayName: "R\u{e9}mi",
            servers: ServerInfo(imapHost: "imap.invalid", imapPort: 993, smtpHost: "smtp.invalid", smtpPort: 465),
            auth: .password)
    }

    /// A message to Anna from an account's default address.
    ///
    /// - Parameter accountID: The sending account.
    /// - Returns: The draft.
    private func draft(from accountID: Int64) -> DraftInfo {
        ComposeDraft(accountID: accountID, to: "anna@studio.example", subject: "Invoice", markdown: "Looks right.").info()
    }

    /// What each queued message is to be signed with, oldest first, read
    /// from the core's database (`outbox.sign`).
    ///
    /// - Returns: `"pgp"`, `"smime"` or `nil` for each row.
    private func queuedSigning() throws -> [String?] {
        var db: OpaquePointer?
        let path: String = directory.appendingPathComponent("store/rimu.db").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT sign FROM outbox ORDER BY id", -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [String?] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(sqlite3_column_text(statement, 0).map { String(cString: $0) })
        }
        return rows
    }

    /// With PGP signing on and the key in the file store, mail is queued
    /// to be signed. With the key folder denied, a refresh does not take
    /// the account to have no key: the draft is refused and no row is
    /// added. With access back and a refresh, signing resumes.
    func testAnUnreadableKeyFolderDoesNotLetMailQueueUnsigned() throws {
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let email: String = "me@example.test"
        let accountID: Int64 = try addAccount(service, email)
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        let key: NewPgpKey = try XCTUnwrap(service.generatePgpKey(name: "Me", email: email))
        try store.store(key.secret, for: email)
        try service.setSignOutgoing(accountID: accountID, signing: .pgp)

        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertEqual(try service.signsFrom(accountID: accountID, from: nil), .pgp)
        _ = try service.send(draft: draft(from: accountID), savedDraftId: nil, undoSeconds: 600)
        XCTAssertEqual(try queuedSigning(), ["pgp"])

        // The folder is there and cannot be read.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secretsFolder.path)
        XCTAssertThrowsError(try store.key(for: email), "a failed lookup, not a missing key")
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertThrowsError(try service.signsFrom(accountID: accountID, from: nil), "not settled as unsigned")
        XCTAssertThrowsError(try service.send(draft: draft(from: accountID), savedDraftId: nil, undoSeconds: 600))
        XCTAssertEqual(try queuedSigning(), ["pgp"], "no unsigned row was added")
        XCTAssertEqual(try service.outbox(accountId: accountID).count, 1)

        // Access back, and a refresh: signing resumes.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secretsFolder.path)
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertEqual(try service.signsFrom(accountID: accountID, from: nil), .pgp)
        _ = try service.send(draft: draft(from: accountID), savedDraftId: nil, undoSeconds: 600)
        XCTAssertEqual(try queuedSigning(), ["pgp", "pgp"])
    }

    /// The control: on first use there is no key folder at all. That is
    /// a confirmed absence, the account is read, and its mail is queued
    /// unsigned as an account without a key is.
    func testAMissingKeyFolderIsNoKey() throws {
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        try service.setSignOutgoing(accountID: accountID, signing: .pgp)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secretsFolder.path))

        XCTAssertNil(try store.key(for: "me@example.test"))
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertNil(try service.signsFrom(accountID: accountID, from: nil))
        _ = try service.send(draft: draft(from: accountID), savedDraftId: nil, undoSeconds: 600)
        XCTAssertEqual(try queuedSigning(), [nil])
    }

    /// Two accounts whose addresses are two spellings of one accented
    /// letter each have their own key: Settings shows each account its
    /// own, Export Public Key writes each account's own, in either order
    /// of making them, and removing one leaves the other's.
    func testTheKeyShownAndExportedIsTheAccountsOwn() async throws {
        let composed: String = "r\u{e9}mi@domain.test"
        let decomposed: String = "re\u{301}mi@domain.test"
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let first: Int64 = try addAccount(service, composed)
        let second: Int64 = try addAccount(service, decomposed)
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openSettings: {}),
            pgpKeys: store
        )
        await model.prepareEncryption()
        await model.loadInitialState()
        let folder: URL = directory.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        /// Export an account's public key and read what was written.
        ///
        /// - Parameter accountID: The account.
        /// - Returns: The file's text, or `nil` when nothing was written.
        func exported(_ accountID: Int64) async -> String? {
            let file: URL = folder.appendingPathComponent("\(UUID().uuidString).asc")
            await model.exportPublicPgpKey(
                for: accountID, panels: KeyPanels(chooseFile: { nil }, chooseSaveLocation: { _ in file }))
            return try? String(contentsOf: file, encoding: .utf8)
        }

        for order in [[first, second], [second, first]] {
            for accountID in order {
                await model.generatePgpKey(for: accountID)
            }
            let ofFirst: PgpKeyInfo = try XCTUnwrap(service.pgpKeyInfo(accountID: first))
            let ofSecond: PgpKeyInfo = try XCTUnwrap(service.pgpKeyInfo(accountID: second))
            XCTAssertNotEqual(ofFirst.keyId, ofSecond.keyId, "the core has a key for each")
            XCTAssertEqual(model.encryption.keys[first]?.keyId, ofFirst.keyId, "\(order): shown for the first")
            XCTAssertEqual(model.encryption.keys[second]?.keyId, ofSecond.keyId, "\(order): shown for the second")
            let exportedFirst: String? = await exported(first)
            let exportedSecond: String? = await exported(second)
            XCTAssertEqual(exportedFirst, ofFirst.publicArmored, "\(order): the first account's file")
            XCTAssertEqual(exportedSecond, ofSecond.publicArmored, "\(order): the second account's file")

            // Removing the key made first leaves the other's display and export.
            let removed: Int64 = order[0]
            let kept: Int64 = order[1]
            let keptKey: PgpKeyInfo = removed == first ? ofSecond : ofFirst
            model.askToRemovePgpKey(for: removed)
            await model.removePgpKey()
            XCTAssertNil(model.encryption.keys[removed], "\(order)")
            XCTAssertNil(service.pgpKeyInfo(accountID: removed), "\(order)")
            XCTAssertEqual(model.encryption.keys[kept]?.keyId, keptKey.keyId, "\(order)")
            let exportedRemoved: String? = await exported(removed)
            let exportedKept: String? = await exported(kept)
            XCTAssertNil(exportedRemoved, "\(order): nothing to export")
            XCTAssertEqual(exportedKept, keptKey.publicArmored, "\(order)")
            // A fresh read of the stores agrees.
            await model.rereadCredentials()
            XCTAssertNil(model.encryption.keys[removed], "\(order)")
            XCTAssertEqual(model.encryption.keys[kept]?.keyId, keptKey.keyId, "\(order)")

            model.askToRemovePgpKey(for: kept)
            await model.removePgpKey()
            XCTAssertNil(service.pgpKeyInfo(accountID: kept), "\(order)")
        }
    }

    // MARK: Undo of Cancel

    /// A message taken back out of the Outbox with Cancel, whose draft
    /// is then opened and closed without an edit, is queued by Undo as
    /// it was queued before: a message that was to be signed with PGP
    /// still is with signing turned off since, and an unsigned one stays
    /// unsigned with signing turned on since. The same holds without
    /// opening the draft, and a draft that was edited is queued as the
    /// account says now. (S/MIME needs a certificate, which this run
    /// cannot give the real core without the Keychain: the core's own
    /// tests cover it.)
    func testUndoOfCancelKeepsTheSigningOfADraftOpenedAndClosedUnchanged() async throws {
        /// What is done with the draft between Cancel and Undo.
        enum Between: CaseIterable {
            /// Nothing.
            case nothing
            /// Opened and closed without an edit.
            case openedAndClosed
            /// Opened, the text changed, closed.
            case edited
        }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            autosaveDelay: .seconds(3600),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openSettings: {}),
            pgpKeys: PgpKeyStore.files(dataDirectory: directory)
        )
        await model.prepareEncryption()
        await model.loadInitialState()
        await model.generatePgpKey(for: accountID)
        XCTAssertNotNil(service.pgpKeyInfo(accountID: accountID))

        let ways: [(queued: OutgoingSigning?, later: OutgoingSigning?)] = [(.pgp, nil), (nil, .pgp)]
        for way in ways {
            for between in Between.allCases {
                let name: String = "queued \(String(describing: way.queued)), \(between)"
                await model.setSignOutgoing(for: accountID, way.queued)
                let outboxID: Int64 = try service.send(draft: draft(from: accountID), savedDraftId: nil, undoSeconds: 600)
                let asQueued: String? = way.queued == nil ? nil : "pgp"
                XCTAssertEqual(try queuedSigning().last, asQueued, name)
                await model.outbox.refresh()

                // The setting changes, then Cancel.
                await model.setSignOutgoing(for: accountID, way.later)
                await model.cancelOutgoing(outboxID)
                guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
                    return XCTFail("\(name): no undo offer")
                }
                switch between {
                case .nothing:
                    break
                case .openedAndClosed, .edited:
                    await model.openSavedDraft(draftID)
                    let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
                    XCTAssertTrue(window.isUntouched, name)
                    if between == .edited {
                        window.setMarkdown(window.draft.markdown + " More.")
                    }
                    await window.windowDidClose()
                    model.compose.remove(window.id)
                }

                await model.perform(.undo)
                let asTheAccountSaysNow: String? = way.later == nil ? nil : "pgp"
                let expected: String? = between == .edited ? asTheAccountSaysNow : asQueued
                XCTAssertEqual(try service.outbox(accountId: accountID).count, 1, "\(name): queued again")
                XCTAssertEqual(try queuedSigning(), [expected], "\(name): the requeued row")

                // Clear the Outbox for the next case.
                let again: Int64 = try XCTUnwrap(try service.outbox(accountId: accountID).first?.id)
                if let left = try service.outgoingToDraft(outboxId: again) {
                    try service.deleteDraft(draftId: left)
                }
                XCTAssertEqual(try queuedSigning(), [], name)
            }
        }
    }
}
