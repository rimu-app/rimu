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
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Give the key folder back its access and remove the temporary directory.
    override func tearDown() async throws {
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
    /// - Parameter folder: The core's data directory; `nil` for the test's.
    /// - Returns: `"pgp"`, `"smime"` or `nil` for each row.
    private func queuedSigning(in folder: URL? = nil) throws -> [String?] {
        var db: OpaquePointer?
        let path: String = (folder ?? directory).appendingPathComponent("store/rimu.db").path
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

    // MARK: A key file of an earlier version, named in another case

    /// `testAnOlderKeyFileNamedInAnotherCase…`, for one order of the two writes.
    ///
    /// The file writer of an earlier version wrote the keys of two
    /// accounts whose addresses differ in the case of an accented
    /// letter, one after the other, to `<email>.pgp`. Only the account
    /// written last is here now, with PGP signing on. Its key is found
    /// in the file whatever case the file's name kept, and its mail is
    /// queued to be signed. The account written first, added back, lost
    /// its key to the second write: that is not "no key", so its mail is
    /// refused, not queued unsigned. A removal settles it as an account
    /// without a key and an import as one with its own; the file from
    /// before keeps its bytes and an unrelated account gets no key.
    ///
    /// - Parameters:
    ///   - first: The address written first.
    ///   - second: The address written second.
    private func checkOlderWrites(first: String, second: String) throws {
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        XCTAssertFalse(sameMailbox(one: first, other: second), "two mailboxes to the core")
        let secondID: Int64 = try addAccount(service, second)
        try service.setSignOutgoing(accountID: secondID, signing: .pgp)
        let firstKey: NewPgpKey = try XCTUnwrap(service.generatePgpKey(name: "First", email: first))
        let secondKey: NewPgpKey = try XCTUnwrap(service.generatePgpKey(name: "Second", email: second))
        try FileManager.default.createDirectory(at: secretsFolder, withIntermediateDirectories: true)
        try firstKey.secret.write(to: secretsFolder.appendingPathComponent("\(first).pgp"), options: [.atomic])
        try secondKey.secret.write(to: secretsFolder.appendingPathComponent("\(second).pgp"), options: [.atomic])
        let names: [String] = try FileManager.default.contentsOfDirectory(atPath: secretsFolder.path)
        let seeded: [Data] = try names.map { try Data(contentsOf: secretsFolder.appendingPathComponent($0)) }
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)

        // The account that is here signs with its key from the older file.
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertEqual(service.pgpKeyInfo(accountID: secondID)?.keyId, secondKey.info.keyId, "\(names)")
        XCTAssertEqual(try service.signsFrom(accountID: secondID, from: nil), .pgp)
        _ = try service.send(draft: draft(from: secondID), savedDraftId: nil, undoSeconds: 600)
        XCTAssertEqual(try queuedSigning(), ["pgp"], "\(names)")

        // The account written first comes back, with signing on.
        let firstID: Int64 = try addAccount(service, first)
        try service.setSignOutgoing(accountID: firstID, signing: .pgp)
        try AppModel.handOverCredentials(to: service, from: store)
        if names.count == 1 {
            // The volume ignores case: its key was written over.
            XCTAssertNil(service.pgpKeyInfo(accountID: firstID), "the other account's key is not its key")
            XCTAssertThrowsError(try service.signsFrom(accountID: firstID, from: nil), "not settled as unsigned")
            XCTAssertThrowsError(try service.send(draft: draft(from: firstID), savedDraftId: nil, undoSeconds: 600))
            XCTAssertEqual(try queuedSigning(), ["pgp"], "no unsigned row was added")
        } else {
            XCTAssertEqual(service.pgpKeyInfo(accountID: firstID)?.keyId, firstKey.info.keyId)
        }
        XCTAssertEqual(try service.signsFrom(accountID: secondID, from: nil), .pgp, "the second account signs on")

        // A removal: the first account is known to have no key.
        try store.remove(for: first)
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertNil(try service.signsFrom(accountID: firstID, from: nil))
        _ = try service.send(draft: draft(from: firstID), savedDraftId: nil, undoSeconds: 600)
        XCTAssertEqual(try queuedSigning(), ["pgp", nil])

        // An import: it signs with its own key.
        let imported: NewPgpKey = try XCTUnwrap(service.generatePgpKey(name: "First", email: first))
        try store.store(imported.secret, for: first)
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertEqual(service.pgpKeyInfo(accountID: firstID)?.keyId, imported.info.keyId)
        _ = try service.send(draft: draft(from: firstID), savedDraftId: nil, undoSeconds: 600)
        _ = try service.send(draft: draft(from: secondID), savedDraftId: nil, undoSeconds: 600)
        XCTAssertEqual(try queuedSigning(), ["pgp", nil, "pgp", "pgp"])
        XCTAssertEqual(service.pgpKeyInfo(accountID: secondID)?.keyId, secondKey.info.keyId)

        // An unrelated account gets no key, and the older files are as they were.
        let otherID: Int64 = try addAccount(service, "other@legacy.test")
        try AppModel.handOverCredentials(to: service, from: store)
        XCTAssertNil(service.pgpKeyInfo(accountID: otherID))
        for (name, bytes) in zip(names, seeded) {
            XCTAssertEqual(try Data(contentsOf: secretsFolder.appendingPathComponent(name)), bytes, "\(name) is as it was")
        }
    }

    /// The lower-case address written first, the upper-case one second.
    func testAnOlderKeyFileNamedInAnotherCaseSignsForTheUpperCaseAccount() throws {
        try checkOlderWrites(first: "r\u{e9}mi@legacy.test", second: "R\u{e9}mi@legacy.test")
    }

    /// The upper-case address written first, the lower-case one second.
    func testAnOlderKeyFileNamedInAnotherCaseSignsForTheLowerCaseAccount() throws {
        try checkOlderWrites(first: "R\u{e9}mi@legacy.test", second: "r\u{e9}mi@legacy.test")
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
                    _ = try service.deleteDraft(draftId: left.draftId)
                }
                XCTAssertEqual(try queuedSigning(), [], name)
            }
        }
    }

    /// A model over the real core with the file key store of the data
    /// directory, nothing sent and nothing saved by a timer.
    ///
    /// - Parameter service: The core.
    /// - Returns: The model, loaded.
    private func makeModel(_ service: RimuMailService) async -> AppModel {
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
        return model
    }

    /// The first account signs with PGP and the second does not. While
    /// the attachment check of a Send runs, the sender is changed to the
    /// second account, or a copy is added: nothing is queued, and the
    /// next press queues what the window shows, with that account's
    /// signing and all its recipients. Unchanged, it is queued at once.
    func testAChangeDuringSendDoesNotQueueAnotherSenderOrSigning() async throws {
        for change in ["nothing", "from", "cc"] {
            let service: RimuMailService = try RimuMailService.open(
                dataDirectory: directory.appendingPathComponent(change), semantic: false)
            let first: Int64 = try addAccount(service, "me@example.test")
            let second: Int64 = try addAccount(service, "other@rimu.example")
            let model: AppModel = await makeModel(service)
            await model.generatePgpKey(for: first)
            await model.setSignOutgoing(for: first, .pgp)
            model.openCompose(
                ComposeDraft(accountID: first, to: "anna@studio.example", subject: "Invoice", markdown: "Looks right."), focus: .body)
            let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            var changed: Bool = false
            // Asked on the main actor once the check of a Send has begun.
            window.attachmentWarning.isEnabled = {
                if window.attachmentWarning.isChecking, !changed {
                    changed = true
                    switch change {
                    case "from":
                        window.chooseFrom(accountID: second, email: "other@rimu.example")
                    case "cc":
                        window.setAddresses(.cc, "team@office.example")
                    default:
                        break
                    }
                }
                return true
            }
            let sent: Int64? = await window.send()
            XCTAssertTrue(changed, change)
            let path: URL = directory.appendingPathComponent(change)
            if change == "nothing" {
                XCTAssertNotNil(sent)
            } else {
                XCTAssertNil(sent, change)
                XCTAssertEqual(try queuedSigning(in: path), [], change)
                XCTAssertEqual(window.phase, .editing, change)
                let again: Int64? = await window.send()
                XCTAssertNotNil(again, change)
            }
            XCTAssertEqual(try queuedSigning(in: path), [change == "from" ? nil : "pgp"], change)
            let queued: [OutboxEntry] = try service.outbox(accountId: change == "from" ? second : first)
            XCTAssertEqual(
                queued.map(\.recipients), [["anna@studio.example"] + (change == "cc" ? ["team@office.example"] : [])], change)
        }
    }

    /// The sending address and the signing of each queued message, oldest first.
    ///
    /// - Parameter folder: The core's data directory.
    /// - Returns: `mail_from` and `sign` of each `outbox` row, as "address|sign".
    private func queuedSenders(in folder: URL) throws -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(folder.appendingPathComponent("store/rimu.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let query: String = "SELECT mail_from || '|' || ifnull(sign, 'none') FROM outbox ORDER BY id"
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(String(cString: sqlite3_column_text(statement, 0)))
        }
        return rows
    }

    /// The account signs with PGP from its own address and has an alias
    /// without a key. While a Send is checked, the alias is made the
    /// default, the alias chosen in the window is removed, or signing is
    /// turned off, in the core only or in the app too: nothing is queued
    /// from another address or without the signature shown. The window
    /// then shows the sender anew, and the next press queues that.
    func testAMessageIsQueuedOnlyFromTheSenderShown() async throws {
        let main: String = "reader@rimu.example"
        let alias: String = "alias@rimu.example"
        for change in ["nothing", "default", "default, keys unread", "removed alias", "signing off"] {
            for appKnows in [false, true] where change != "nothing" || appKnows {
                let name: String = "\(change), app knows: \(appKnows)"
                let folder: URL = directory.appendingPathComponent(name)
                let service: RimuMailService = try RimuMailService.open(dataDirectory: folder, semantic: false)
                let accountID: Int64 = try addAccount(service, main)
                let otherID: Int64 = try addAccount(service, "other@rimu.example")
                _ = try service.addSenderAddress(accountId: accountID, email: alias, displayName: "Alias")
                let model: AppModel = await makeModel(service)
                await model.generatePgpKey(for: accountID)
                await model.setSignOutgoing(for: accountID, .pgp)
                var start: ComposeDraft = ComposeDraft(
                    accountID: accountID, to: "anna@studio.example", subject: "Invoice", markdown: "Looks right.")
                start.fromAddress = change == "removed alias" ? alias : nil
                model.openCompose(start, focus: .body)
                let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
                await window.signingTask?.value
                XCTAssertEqual(window.signing, change == "removed alias" ? nil : .pgp, name)
                let secret: Data = try XCTUnwrap(PgpKeyStore.files(dataDirectory: directory).key(for: main))
                /// Hand the key over with these accounts read; another one's makes the lookup incomplete.
                func readKeys(of accounts: [Int64]) {
                    _ = service.setPgpSecretKeys(
                        keys: [StoredPgpSecret(accountId: accountID, secret: secret)], accountsRead: accounts)
                }

                var changed: Bool = false
                // Asked on the main actor once the check of a Send has begun.
                window.attachmentWarning.isEnabled = {
                    guard window.attachmentWarning.isChecking, !changed else {
                        return true
                    }
                    changed = true
                    switch change {
                    case "default":
                        try? service.setDefaultSender(accountId: accountID, email: alias)
                    case "default, keys unread":
                        // How the alias would sign is not known then.
                        readKeys(of: [accountID])
                        try? service.setDefaultSender(accountId: accountID, email: alias)
                    case "removed alias":
                        _ = try? service.removeSenderAddress(accountId: accountID, email: alias)
                    case "signing off":
                        try? service.setSignOutgoing(accountID: accountID, signing: nil)
                    default:
                        break
                    }
                    if appKnows, let accounts = try? service.accounts() {
                        // As `refreshSendersOfOpenDrafts` does.
                        window.accounts = accounts
                        window.refreshSigning()
                    }
                    return true
                }
                let sent: Int64? = await window.send()
                XCTAssertTrue(changed, name)
                if change != "nothing" {
                    XCTAssertNil(sent, name)
                    XCTAssertEqual(try queuedSenders(in: folder), [], name)
                    XCTAssertEqual(window.phase, .editing, name)
                    XCTAssertNil(window.sendError, name)
                    // The app reads the accounts again when the core refused; here also when it knew.
                    let shown: String = change.hasPrefix("default") ? alias : main
                    for _ in 0..<200 where window.currentFrom?.email != shown || (change == "signing off" && window.signing != nil) {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    XCTAssertEqual(window.currentFrom?.email, shown, name)
                    await window.signingTask?.value
                    XCTAssertEqual(window.signing, change == "removed alias" ? .pgp : nil, name)
                    readKeys(of: [accountID, otherID])
                    let again: Int64? = await window.send()
                    XCTAssertNotNil(again, name)
                }
                let expected: String
                switch change {
                case "default", "default, keys unread":
                    expected = "\(alias)|none"
                case "signing off":
                    expected = "\(main)|none"
                default:
                    expected = "\(main)|pgp"
                }
                XCTAssertEqual(try queuedSenders(in: folder), [expected], name)
            }
        }
    }

    /// A forward queued unsigned by an account that puts its text
    /// footer at the end and does not add it to forwards by itself;
    /// then PGP signing is turned on and the forward cancelled. Ticking
    /// "Add signature" in its draft, as the first and only change, is
    /// an edit: Undo queues the message with the footer and to be
    /// signed, as the account says now. Opened and closed without that,
    /// it comes back unsigned and without the footer, as it was queued.
    func testUndoOfCancelTakesAFooterChoiceOnAForwardForAnEdit() async throws {
        let footer: String = "Reader of Rimu"
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        try service.updateAccount(accountId: accountID, displayName: "Me", signature: footer)
        try service.setSignatureOptions(
            accountId: accountID,
            options: SignatureChoices(onNew: false, onReplies: false, onForwards: false, position: .atEnd))
        let model: AppModel = await makeModel(service)
        await model.generatePgpKey(for: accountID)
        var forward: ComposeDraft = ComposeDraft(
            accountID: accountID, to: "anna@studio.example", subject: "Fwd: Invoice", markdown: "See below.")
        forward.quoted = QuotedOriginal(
            html: "<p>---------- Forwarded message ----------</p><p>The original</p>",
            text: "---------- Forwarded message ----------\nThe original\n")

        for ticks in [true, false] {
            await model.setSignOutgoing(for: accountID, nil)
            let outboxID: Int64 = try service.send(draft: forward.info(), savedDraftId: nil, undoSeconds: 600)
            XCTAssertEqual(try queuedSigning(), [nil])
            await model.outbox.refresh()
            await model.setSignOutgoing(for: accountID, .pgp)
            await model.cancelOutgoing(outboxID)
            guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
                return XCTFail("no undo offer")
            }

            await model.openSavedDraft(draftID)
            let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
            XCTAssertNotNil(window.draft.quoted, "a forward with its original")
            XCTAssertFalse(window.addsSignature, "not added by itself")
            if ticks {
                window.setAddsSignature(true)
                XCTAssertFalse(window.isUntouched, "the checkbox is an edit")
            }
            await window.windowDidClose()
            model.compose.remove(window.id)
            await model.perform(.undo)

            XCTAssertEqual(try queuedSigning(), [ticks ? "pgp" : nil], "ticked: \(ticks)")
            let again: Int64 = try XCTUnwrap(try service.outbox(accountId: accountID).first?.id)
            let message: OutgoingMessage = try XCTUnwrap(try service.outgoingMessage(outboxId: again))
            let shown: String = message.document + (message.quotedDocument ?? "")
            XCTAssertEqual(shown.contains(footer), ticks, "the footer in the queued message, ticked: \(ticks)")

            if let left = try service.outgoingToDraft(outboxId: again) {
                _ = try service.deleteDraft(draftId: left.draftId)
            }
        }
    }

    /// A forward whose "Add signature" box the user set against the
    /// account's switch before sending keeps that through Cancel and
    /// Undo: the draft that comes out of the Outbox has the box as it
    /// was, and the message queued again has the same body, with the
    /// footer the user added or without the one the user took out, and
    /// is still to be signed. So it is after the draft was opened and
    /// closed without an edit. Changing the box after Cancel is an edit
    /// and changes the footer. The account's footer text is changed
    /// after the message was queued: the message queued again without
    /// an edit has the footer it was queued with, and one whose box was
    /// ticked after Cancel gets the account's footer of now. (The
    /// plain-text part, and a reply, which needs a stored message to
    /// answer, are compared in the core's
    /// `a_footer_choice_made_before_queueing_survives_cancel_and_undo`
    /// and `the_footer_a_message_was_queued_with_comes_back_whole_and_as_it_was`.)
    func testUndoOfCancelKeepsAFooterChoiceMadeBeforeQueueing() async throws {
        /// What is done with the draft between Cancel and Undo.
        enum Between: CaseIterable {
            /// Nothing.
            case nothing
            /// Opened and closed without an edit.
            case openedAndClosed
            /// Opened, the box set the other way, closed.
            case boxChanged
        }
        let footer: String = "Reader of Rimu, +31 20 555 0100"
        let newFooter: String = "Other contact"
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        let model: AppModel = await makeModel(service)
        await model.generatePgpKey(for: accountID)
        await model.setSignOutgoing(for: accountID, .pgp)

        /// The body of the one queued message, as the Outbox shows it.
        func queuedBody() throws -> [String?] {
            let id: Int64 = try XCTUnwrap(try service.outbox(accountId: accountID).first?.id)
            let message: OutgoingMessage = try XCTUnwrap(try service.outgoingMessage(outboxId: id))
            return [message.document, message.quotedDocument]
        }

        // (the account's switch for forwards, the box before queueing)
        for (switchOn, box) in [(true, false), (false, true)] {
            await model.setSignatureChoices(
                SignatureChoices(onNew: false, onReplies: false, onForwards: switchOn, position: .atEnd), for: accountID)
            for between in Between.allCases {
                let name: String = "switch \(switchOn), box \(box), \(between)"
                let named: Bool = await model.updateAccount(accountID, displayName: "Me", signature: footer)
                XCTAssertTrue(named)
                var forward: ComposeDraft = ComposeDraft(
                    accountID: accountID, to: "anna@studio.example", subject: "Fwd: Invoice", markdown: "See below.")
                forward.quoted = QuotedOriginal(
                    html: "<p>---------- Forwarded message ----------</p><p>The original</p>",
                    text: "---------- Forwarded message ----------\nThe original\n")
                forward.addsSignature = box
                let outboxID: Int64 = try service.send(draft: forward.info(), savedDraftId: nil, undoSeconds: 600)
                let original: [String?] = try queuedBody()
                XCTAssertEqual(original.contains { $0?.contains(footer) ?? false }, box, "\(name): as queued")
                XCTAssertEqual(try queuedSigning(), ["pgp"], name)
                await model.outbox.refresh()

                // The account's footer changes, then Cancel.
                let changed: Bool = await model.updateAccount(accountID, displayName: "Me", signature: newFooter)
                XCTAssertTrue(changed)
                await model.cancelOutgoing(outboxID)
                guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
                    return XCTFail("\(name): no undo offer")
                }
                XCTAssertEqual(try service.loadDraft(draftId: draftID).addsSignature, box, "\(name): the cancelled draft")
                switch between {
                case .nothing:
                    break
                case .openedAndClosed, .boxChanged:
                    await model.openSavedDraft(draftID)
                    let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
                    XCTAssertEqual(window.addsSignature, box, "\(name): the box of the reopened draft")
                    XCTAssertTrue(window.isUntouched, name)
                    if between == .boxChanged {
                        window.setAddsSignature(!box)
                    }
                    await window.windowDidClose()
                    model.compose.remove(window.id)
                }

                await model.perform(.undo)
                XCTAssertEqual(try queuedSigning(), ["pgp"], "\(name): still to be signed")
                let again: [String?] = try queuedBody()
                if between == .boxChanged {
                    // An edit: the account's footer of now, or none.
                    XCTAssertEqual(again.contains { $0?.contains(newFooter) ?? false }, !box, "\(name): the edit is sent")
                    XCTAssertFalse(again.contains { $0?.contains(footer) ?? false }, "\(name): not the earlier footer")
                } else {
                    XCTAssertEqual(again, original, "\(name): the body as it was queued")
                    XCTAssertFalse(again.contains { $0?.contains(newFooter) ?? false }, "\(name): not the new footer")
                }

                // Clear the Outbox for the next case.
                let left: Int64 = try XCTUnwrap(try service.outbox(accountId: accountID).first?.id)
                if let draft = try service.outgoingToDraft(outboxId: left) {
                    _ = try service.deleteDraft(draftId: draft.draftId)
                }
            }
        }
    }

    /// A forward queued with the box ticked, to be signed with PGP; the
    /// account's footer is changed, the forward cancelled and its draft
    /// opened, the box cleared and the text changed. Undo then queues
    /// the draft as the window holds it, whether the window was closed
    /// and saved before Undo, is closing with its last save still to
    /// run, or is still open with the edit not saved yet: never the
    /// text and the footer that were saved before the edit. The draft
    /// is gone afterwards and the window reports no failed save. (That
    /// the core itself never queues an older version than the one
    /// saved is tested there, in `outgoing_cancel_undo.rs`.)
    func testUndoOfCancelQueuesWhatTheWindowWasStillSaving() async throws {
        /// Where the window's last save is when Undo is pressed.
        enum LastSave: CaseIterable {
            /// Done: the window closed and its save was awaited.
            case done
            /// On its way: the close has started and Undo follows at once.
            case onItsWay
            /// Not started: the window is open, the autosave not due yet.
            case notStarted
        }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        let model: AppModel = await makeModel(service)
        await model.generatePgpKey(for: accountID)
        await model.setSignOutgoing(for: accountID, .pgp)
        await model.setSignatureChoices(
            SignatureChoices(onNew: false, onReplies: false, onForwards: false, position: .atEnd), for: accountID)

        for lastSave in LastSave.allCases {
            // The overlapping case more than once: its order is up to the scheduler.
            for run in 0..<(lastSave == .onItsWay ? 5 : 1) {
                let name: String = "\(lastSave), run \(run)"
                let named: Bool = await model.updateAccount(accountID, displayName: "Me", signature: "Footer test")
                XCTAssertTrue(named)
                var forward: ComposeDraft = ComposeDraft(
                    accountID: accountID, to: "anna@studio.example", subject: "Fwd: Invoice", markdown: "Keep signed")
                forward.quoted = QuotedOriginal(
                    html: "<p>---------- Forwarded message ----------</p><p>The original</p>",
                    text: "---------- Forwarded message ----------\nThe original\n")
                forward.addsSignature = true
                let outboxID: Int64 = try service.send(draft: forward.info(), savedDraftId: nil, undoSeconds: 600)
                await model.outbox.refresh()
                let changed: Bool = await model.updateAccount(accountID, displayName: "Me", signature: "Other contact")
                XCTAssertTrue(changed)
                await model.cancelOutgoing(outboxID)
                guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
                    return XCTFail("\(name): no undo offer")
                }
                await model.openSavedDraft(draftID)
                let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
                window.setAddsSignature(false)
                window.setMarkdown("Updated message")

                switch lastSave {
                case .done:
                    await window.windowDidClose()
                    model.compose.windowClosed(window.id)
                    await model.perform(.undo)
                case .onItsWay:
                    // As the window's `onDisappear` does.
                    let closing: Task<Void, Never> = Task { @MainActor in
                        await window.windowDidClose()
                        model.compose.windowClosed(window.id)
                    }
                    await model.perform(.undo)
                    await closing.value
                case .notStarted:
                    await model.perform(.undo)
                    // The window is done: Send in it queues no second copy.
                    XCTAssertNotEqual(window.phase, .editing, name)
                    let second: Int64? = await window.send()
                    XCTAssertNil(second, name)
                }

                XCTAssertNil(model.notice, name)
                XCTAssertNil(window.saveError, "\(name): no save was lost")
                let queued: [OutboxEntry] = try service.outbox(accountId: accountID)
                XCTAssertEqual(queued.count, 1, name)
                let id: Int64 = try XCTUnwrap(queued.first?.id)
                let message: OutgoingMessage = try XCTUnwrap(try service.outgoingMessage(outboxId: id))
                let body: String = [message.document, message.quotedDocument].compactMap { $0 }.joined(separator: "\n")
                XCTAssertTrue(body.contains("Updated message"), "\(name): \(body)")
                for stale in ["Keep signed", "Footer test", "Other contact"] {
                    XCTAssertFalse(body.contains(stale), "\(name): \(stale) in \(body)")
                }
                XCTAssertEqual(try queuedSigning(), ["pgp"], "\(name): still to be signed")
                XCTAssertThrowsError(try service.loadDraft(draftId: draftID), "\(name): the draft is the message now")

                // Clear the Outbox for the next case.
                if let draft = try service.outgoingToDraft(outboxId: id) {
                    _ = try service.deleteDraft(draftId: draft.draftId)
                }
            }
        }
    }

    /// Run SQL on the store's database file, beside the core.
    ///
    /// - Parameter sql: The statements.
    /// - Throws: When the database cannot be opened or refuses them.
    private func runSQL(_ sql: String) throws {
        var db: OpaquePointer?
        let path: String = directory.appendingPathComponent("store").appendingPathComponent("rimu.db").path
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            throw RimuError.Storage(message: "cannot open \(path)")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5_000)
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw RimuError.Storage(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// The window's last save is refused by the database (a trigger
    /// rejects the update that carries the new text). Undo with the
    /// window open queues nothing: the saved draft is still the
    /// cancelled message, the window keeps the edit and says the save
    /// failed, and the offer is back. With the trigger gone, Undo queues
    /// one message: the edit, without the footer the edit cleared, to
    /// be signed.
    func testUndoOfCancelQueuesNothingWhenTheLastSaveFails() async throws {
        try await undoWithAFailingSave(closedFirst: false)
    }

    /// The same when the window was closed before Undo, its closing save
    /// refused, and nothing but the app holds its editor.
    func testUndoOfCancelQueuesNothingAfterAFailedClose() async throws {
        try await undoWithAFailingSave(closedFirst: true)
    }

    /// The body of the two tests above.
    ///
    /// - Parameter closedFirst: Whether the window closes, and the test
    ///   lets go of its editor, before Undo.
    /// - Throws: When a step of the setup fails.
    private func undoWithAFailingSave(closedFirst: Bool) async throws {
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        let model: AppModel = await makeModel(service)
        await model.generatePgpKey(for: accountID)
        await model.setSignOutgoing(for: accountID, .pgp)
        await model.setSignatureChoices(
            SignatureChoices(onNew: false, onReplies: false, onForwards: false, position: .atEnd), for: accountID)
        let named: Bool = await model.updateAccount(accountID, displayName: "Me", signature: "Footer test")
        XCTAssertTrue(named)
        var forward: ComposeDraft = ComposeDraft(
            accountID: accountID, to: "anna@studio.example", subject: "Fwd: Invoice", markdown: "Keep signed")
        forward.quoted = QuotedOriginal(
            html: "<p>---------- Forwarded message ----------</p><p>The original</p>",
            text: "---------- Forwarded message ----------\nThe original\n")
        forward.addsSignature = true
        let outboxID: Int64 = try service.send(draft: forward.info(), savedDraftId: nil, undoSeconds: 600)
        await model.outbox.refresh()
        await model.cancelOutgoing(outboxID)
        guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
            return XCTFail("no undo offer")
        }
        await model.openSavedDraft(draftID)
        try runSQL(
            """
            CREATE TRIGGER reject_edit BEFORE UPDATE ON draft WHEN NEW.markdown LIKE '%Updated message%'
            BEGIN SELECT RAISE(ABORT, 'rejected for the test'); END;
            """)
        try await { @MainActor in
            let opened: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
            opened.setAddsSignature(false)
            opened.setMarkdown("Updated message")
            if closedFirst {
                await opened.windowDidClose()
                model.compose.windowClosed(opened.id)
                XCTAssertNotNil(opened.saveError, "the close reported the error")
            }
        }()
        await model.perform(.undo)
        XCTAssertEqual(try service.outbox(accountId: accountID).count, 0, "nothing is queued")
        XCTAssertEqual(try service.loadDraft(draftId: draftID).markdown, "Keep signed", "the saved draft stays")
        let window: ComposeModel = try XCTUnwrap(model.compose.editors(ofDraft: draftID).first, "the edit is kept")
        XCTAssertEqual(model.compose.editors(ofDraft: draftID).count, 1)
        XCTAssertEqual(window.phase, .editing)
        XCTAssertEqual(window.draft.markdown, "Updated message")
        XCTAssertNotNil(window.saveError)
        guard case .outgoingCancelled(let offered, _) = model.undo.offer?.kind else {
            return XCTFail("the offer is not back")
        }
        XCTAssertEqual(offered, draftID)

        try runSQL("DROP TRIGGER reject_edit;")
        await model.perform(.undo)
        let queued: [OutboxEntry] = try service.outbox(accountId: accountID)
        XCTAssertEqual(queued.count, 1)
        let id: Int64 = try XCTUnwrap(queued.first?.id)
        let message: OutgoingMessage = try XCTUnwrap(try service.outgoingMessage(outboxId: id))
        let body: String = [message.document, message.quotedDocument].compactMap { $0 }.joined(separator: "\n")
        XCTAssertTrue(body.contains("Updated message"), body)
        XCTAssertFalse(body.contains("Keep signed") || body.contains("Footer test"), body)
        XCTAssertEqual(try queuedSigning(), ["pgp"])
        XCTAssertNil(window.saveError)
        let second: Int64? = await window.send()
        XCTAssertNil(second)
        XCTAssertEqual(try service.outbox(accountId: accountID).count, 1, "one copy")
    }

    /// Trash in the window of a cancelled forward while the database
    /// refuses to delete the draft (a trigger): nothing is discarded and
    /// no second draft is made. Undo of Cancel afterwards queues the
    /// window's edit, without the footer the edit cleared, to be signed,
    /// and no draft is left.
    func testAFailedTrashLeavesNoOlderMessageForUndo() async throws {
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let accountID: Int64 = try addAccount(service, "me@example.test")
        let model: AppModel = await makeModel(service)
        await model.generatePgpKey(for: accountID)
        await model.setSignOutgoing(for: accountID, .pgp)
        await model.setSignatureChoices(
            SignatureChoices(onNew: false, onReplies: false, onForwards: false, position: .atEnd), for: accountID)
        let named: Bool = await model.updateAccount(accountID, displayName: "Me", signature: "Footer test")
        XCTAssertTrue(named)
        var forward: ComposeDraft = ComposeDraft(
            accountID: accountID, to: "anna@studio.example", subject: "Fwd: Invoice", markdown: "Keep signed")
        forward.quoted = QuotedOriginal(
            html: "<p>---------- Forwarded message ----------</p><p>The original</p>",
            text: "---------- Forwarded message ----------\nThe original\n")
        forward.addsSignature = true
        let outboxID: Int64 = try service.send(draft: forward.info(), savedDraftId: nil, undoSeconds: 600)
        await model.outbox.refresh()
        await model.cancelOutgoing(outboxID)
        guard case .outgoingCancelled(let draftID, _) = model.undo.offer?.kind else {
            return XCTFail("no undo offer")
        }
        XCTAssertTrue(try service.draftIsCancelledMessage(draftId: draftID), "the store says what the draft is")
        await model.openSavedDraft(draftID)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == draftID })
        XCTAssertTrue(window.isCancelledMessage)
        window.setAddsSignature(false)
        window.setMarkdown("Updated message")

        try runSQL(
            """
            CREATE TRIGGER reject_delete BEFORE DELETE ON draft
            BEGIN SELECT RAISE(ABORT, 'rejected for the test'); END;
            """)
        await window.discard()
        try runSQL("DROP TRIGGER reject_delete;")
        XCTAssertFalse(window.isDiscarded)
        XCTAssertEqual(window.savedDraftID, draftID)
        XCTAssertNotNil(window.saveError)
        XCTAssertEqual(try service.drafts().map(\.id), [draftID], "one draft, the same")
        guard case .outgoingCancelled(let offered, _) = model.undo.offer?.kind else {
            return XCTFail("the discard that did not happen took the offer")
        }
        XCTAssertEqual(offered, draftID)

        await model.perform(.undo)
        let queued: [OutboxEntry] = try service.outbox(accountId: accountID)
        XCTAssertEqual(queued.count, 1)
        let id: Int64 = try XCTUnwrap(queued.first?.id)
        let message: OutgoingMessage = try XCTUnwrap(try service.outgoingMessage(outboxId: id))
        let body: String = [message.document, message.quotedDocument].compactMap { $0 }.joined(separator: "\n")
        XCTAssertTrue(body.contains("Updated message"), body)
        XCTAssertFalse(body.contains("Keep signed") || body.contains("Footer test"), body)
        XCTAssertEqual(try queuedSigning(), ["pgp"])
        XCTAssertTrue(try service.drafts().isEmpty, "no draft is left")
    }
}
