import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The user's own keys (Settings › Accounts › Encryption), the "Search
/// encrypted mail" choice and "Add Key…", over the fake core and a key
/// store in a temporary folder.
@MainActor
final class EncryptionSettingsTests: XCTestCase {
    /// A temporary data directory, removed after each test.
    private var directory: URL!
    /// The preferences, which every run of the app in a test shares.
    private var preferences: MemoryPreferences!

    /// Create the temporary directory and the preferences.
    override func setUp() async throws {
        preferences = MemoryPreferences()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-enc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Remove the temporary directory.
    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// A model over a fake with Work and Personal and a file key store.
    ///
    /// - Parameter openedSettings: Counts calls of "show Settings".
    /// - Returns: The fake, the store and the model.
    private func makeApp(openedSettings: LockedBox<Int> = LockedBox(0)) async -> (FakeMailService, PgpKeyStore, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, openSettings: { openedSettings.update { $0 += 1 } }),
            pendingSearchOptOut: optOut,
            pgpKeys: store
        )
        await model.prepareEncryption()
        await model.loadInitialState()
        return (service, store, model)
    }

    /// Panels that pick a file with the given contents and save to a file in the temporary folder.
    ///
    /// - Parameter contents: The "key file", or `nil` for a cancelled panel.
    /// - Returns: The panels.
    private func panels(file contents: String?) throws -> KeyPanels {
        let directory: URL = self.directory
        var chosen: URL?
        if let contents {
            let url: URL = directory.appendingPathComponent("chosen.key")
            try Data(contents.utf8).write(to: url)
            chosen = url
        }
        return KeyPanels(
            chooseFile: { chosen },
            chooseSaveLocation: { name in directory.appendingPathComponent(name) })
    }

    /// The app started again, with the preferences of the run before.
    ///
    /// - Parameters:
    ///   - service: The core of the data directory.
    ///   - model: The run before.
    ///   - folder: The data directory; `nil` for that of the run before.
    /// - Returns: The model, before `prepareEncryption`.
    private func restart(over service: FakeMailService, after model: AppModel, in folder: URL? = nil) -> AppModel {
        let folder: URL = folder ?? directory
        return AppModel(
            service: service, secrets: SecretStore(dataDirectory: folder, keychain: { _, _ in nil }),
            environment: model.environment, pendingSearchOptOut: FilePendingSearchOptOut(directory: folder, preferences: preferences),
            pgpKeys: PgpKeyStore.files(dataDirectory: folder))
    }

    /// The note of the data directory.
    private var optOut: FilePendingSearchOptOut {
        FilePendingSearchOptOut(directory: directory, preferences: preferences)
    }

    /// Whether an opt-out waits for the data directory.
    private var isOptOutNoted: Bool {
        optOut.isNoted
    }

    /// Have a fake start with the search on or off.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - on: Whether it is on.
    private func start(_ service: FakeMailService, searching on: Bool) throws {
        _ = try service.setSearchEncryptedMail(on: on)
        XCTAssertEqual(try service.storedSearchEncryptedMail(), on)
    }

    /// Wait until a condition holds (background work reached the model).
    ///
    /// - Parameter condition: The condition.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// At launch stored keys reach the core before mail is shown, and a development run leaves the Keychain's certificates alone.
    func testLaunchHandsStoredKeysToTheCore() async throws {
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        try store.store(Data("key:9A3F62C17B0ED455:gleb@work.example".utf8), for: "gleb@work.example")
        let (service, _, model) = await makeApp()

        XCTAssertEqual(model.encryption.keys[1]?.keyId, "9A3F62C17B0ED455")
        XCTAssertNil(model.encryption.keys[2])
        XCTAssertNotNil(service.pgpSecret(for: "gleb@work.example"))
        XCTAssertEqual(service.encryptionStore.keychainReadCount, 0)
        await waitUntil { service.encryptionStore.relistCount == 1 }
        XCTAssertEqual(service.encryptionStore.relistCount, 1, "lists are brought in line once")
    }

    /// The packaged app's store has the core read the Keychain's certificates, and they show per account.
    func testAStoreThatReadsCertificatesLoadsThem() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.encryptionStore.addCertificate(
            OwnSmimeCertificate(issuer: "Sectigo", notAfter: 1_804_075_200), for: "gleb@work.example")
        let store: PgpKeyStore = PgpKeyStore(
            readsKeychainCertificates: true, reader: { _ in nil }, writer: { _, _ in }, remover: { _ in })
        let model: AppModel = AppModel(
            service: service, secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }), pgpKeys: store)
        await model.prepareEncryption()

        XCTAssertEqual(service.encryptionStore.keychainReadCount, 1)
        XCTAssertEqual(model.encryption.certificates[1]?.issuer, "Sectigo")
    }

    /// "Generate" makes a key for the account's address, keeps it, hands it to the core and relists.
    func testGenerateKeepsAKey() async {
        let (service, store, model) = await makeApp()
        await waitUntil { service.encryptionStore.relistCount == 1 }
        await model.generatePgpKey(for: 1)

        XCTAssertEqual(model.encryption.keys[1]?.keyId, "0123456789ABCDEF")
        XCTAssertEqual(try store.key(for: "gleb@work.example"), service.pgpSecret(for: "gleb@work.example"))
        XCTAssertNotNil(try store.key(for: "gleb@work.example"))
        XCTAssertNil(try store.key(for: "gleb@fastmail.example"))
        await waitUntil { service.encryptionStore.relistCount == 2 }
        XCTAssertEqual(service.encryptionStore.relistCount, 2)
    }

    /// "Import…" of an unlocked key keeps it without asking anything.
    func testImportOfAnUnlockedKey() async throws {
        let (_, store, model) = await makeApp()
        await model.importPgpKey(for: 2, panels: try panels(file: "key:41C7D0B39E158F2A"))

        XCTAssertNil(model.encryption.importForm)
        XCTAssertEqual(model.encryption.keys[2]?.keyId, "41C7D0B39E158F2A")
        XCTAssertNotNil(try store.key(for: "gleb@fastmail.example"))
    }

    /// A locked key opens the passphrase dialog; a wrong passphrase keeps it open, the right one imports.
    func testImportOfALockedKeyAsksForThePassphrase() async throws {
        let (_, store, model) = await makeApp()
        await model.importPgpKey(for: 1, panels: try panels(file: "locked:sesame:41C7D0B39E158F2A"))

        XCTAssertEqual(model.encryption.importForm?.accountID, 1)
        XCTAssertEqual(model.encryption.importForm?.canImport, false)
        XCTAssertNil(try store.key(for: "gleb@work.example"))
        await model.submitPgpImport()
        XCTAssertNotNil(model.encryption.importForm, "nothing typed: nothing happens")

        model.encryption.importForm?.passphrase = "wrong"
        await model.submitPgpImport()
        XCTAssertNotNil(model.encryption.importForm)
        XCTAssertEqual(model.notice, "Wrong passphrase")
        XCTAssertNil(try store.key(for: "gleb@work.example"))

        model.encryption.importForm?.passphrase = "sesame"
        await model.submitPgpImport()
        XCTAssertNil(model.encryption.importForm)
        XCTAssertEqual(model.encryption.keys[1]?.keyId, "41C7D0B39E158F2A")
        XCTAssertNotNil(try store.key(for: "gleb@work.example"))
    }

    /// Cancel closes the passphrase dialog and keeps nothing.
    func testCancellingThePassphraseDialog() async throws {
        let (_, store, model) = await makeApp()
        await model.importPgpKey(for: 1, panels: try panels(file: "locked:sesame:41C7D0B39E158F2A"))
        model.cancelPgpImport()

        XCTAssertNil(model.encryption.importForm)
        XCTAssertNil(try store.key(for: "gleb@work.example"))
    }

    /// Cancel while the key is read keeps nothing and says nothing, whatever
    /// the passphrase, and a dialog opened since stays as it is.
    func testCancellingWhileTheKeyIsRead() async throws {
        for (passphrase, opensAnother) in [("sesame", false), ("sesame", true), ("wrong", false), ("wrong", true)] {
            let (service, store, model) = await makeApp()
            let locked: KeyPanels = try panels(file: "locked:sesame:41C7D0B39E158F2A")
            await model.importPgpKey(for: 1, panels: locked)
            model.encryption.importForm?.passphrase = passphrase
            let hold: HeldCall = HeldCall()
            service.encryptionStore.beforeImport { hold.wait() }
            let reading: Task<Void, Never> = Task { await model.submitPgpImport() }
            await waitUntil { hold.isWaiting }
            model.cancelPgpImport()
            if opensAnother {
                service.encryptionStore.beforeImport {}
                await model.importPgpKey(for: 2, panels: locked)
                model.encryption.importForm?.passphrase = "typed"
            }
            hold.release()
            await reading.value
            XCTAssertNil(try store.key(for: "gleb@work.example"))
            XCTAssertNil(model.encryption.keys[1])
            XCTAssertNil(model.notice)
            XCTAssertEqual(model.encryption.importForm?.passphrase, opensAnother ? "typed" : nil)
        }
    }

    /// A file that is not a key, and a cancelled panel, keep nothing.
    func testImportOfSomethingElse() async throws {
        let (_, store, model) = await makeApp()
        await model.importPgpKey(for: 1, panels: try panels(file: "hello"))
        XCTAssertEqual(model.notice, "Not a PGP secret key")
        XCTAssertNil(try store.key(for: "gleb@work.example"))

        model.notice = nil
        await model.importPgpKey(for: 1, panels: try panels(file: nil))
        XCTAssertNil(model.notice)
        XCTAssertNil(model.encryption.importForm)
    }

    /// "Export Public Key…" writes the armored public key under "<address>.asc".
    func testExportWritesThePublicKey() async throws {
        let (_, _, model) = await makeApp()
        await model.generatePgpKey(for: 1)
        await model.exportPublicPgpKey(for: 1, panels: try panels(file: nil))

        let saved: String = try String(
            contentsOf: directory.appendingPathComponent("gleb@work.example.asc"), encoding: .utf8)
        XCTAssertEqual(saved, "PUBLIC 0123456789ABCDEF")
    }

    /// "Remove…" asks first; Cancel keeps the key, Remove deletes it from the store and the core.
    func testRemoveAsksFirst() async {
        let (service, store, model) = await makeApp()
        await model.generatePgpKey(for: 1)

        model.askToRemovePgpKey(for: 1)
        XCTAssertEqual(model.encryption.removalCandidate, 1)
        XCTAssertNotNil(try store.key(for: "gleb@work.example"), "asking removes nothing")
        model.cancelPgpKeyRemoval()
        XCTAssertNil(model.encryption.removalCandidate)
        XCTAssertNotNil(try store.key(for: "gleb@work.example"))

        model.askToRemovePgpKey(for: 1)
        await model.removePgpKey()
        XCTAssertNil(model.encryption.removalCandidate)
        XCTAssertNil(try store.key(for: "gleb@work.example"))
        XCTAssertNil(service.pgpSecret(for: "gleb@work.example"))
        XCTAssertNil(model.encryption.keys[1])
    }

    /// The search choice is off at first, reaches the core, and goes back when the core fails.
    func testSearchEncryptedMailChoice() async {
        let (service, _, model) = await makeApp()
        XCTAssertFalse(model.encryption.searchesEncryptedMail)

        model.setSearchEncryptedMail(true)
        XCTAssertTrue(model.encryption.searchesEncryptedMail)
        await waitUntil { service.encryptionStore.searchChoice() }
        XCTAssertTrue(service.encryptionStore.searchChoice())

        service.encryptionStore.fail(with: RimuError.Storage(message: "disk"))
        model.setSearchEncryptedMail(false)
        await waitUntil { model.notice != nil }
        XCTAssertTrue(model.encryption.searchesEncryptedMail, "the checkbox goes back")
        XCTAssertTrue(service.encryptionStore.searchChoice())
    }

    /// Choices made in quick succession reach the core one after the other:
    /// while the first takes long, no later one overtakes it, those in
    /// between are left out, and the last one holds in the checkbox, in the
    /// core and after a restart.
    func testQuickSearchChoicesAreWrittenInOrder() async {
        for (clicks, written) in [
            ([true, false], [true, false]), ([false, true], [false, true]), ([true, false, true], [true]),
            ([false, true, false, true], [false, true]),
        ] {
            let (service, store, model) = await makeApp()
            let hold: HeldCall = HeldCall()
            let isFirst: LockedBox<Bool> = LockedBox(true)
            service.encryptionStore.beforeSearchChoice { _ in
                var waits: Bool = false
                isFirst.update { (waits, $0) = ($0, false) }
                if waits { hold.wait() }
            }
            model.setSearchEncryptedMail(clicks[0])
            await waitUntil { hold.isWaiting }
            for click in clicks.dropFirst() {
                model.setSearchEncryptedMail(click)
                XCTAssertEqual(model.encryption.searchesEncryptedMail, click)
            }
            // Long enough for a write that does not wait for the first one.
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(service.encryptionStore.searchChoices, [], "\(clicks)")
            hold.release()
            await model.encryption.searchChoiceWriter?.value

            XCTAssertEqual(service.encryptionStore.searchChoices, written, "\(clicks)")
            XCTAssertEqual(service.encryptionStore.searchChoice(), clicks.last, "\(clicks)")
            XCTAssertEqual(model.encryption.searchesEncryptedMail, clicks.last, "\(clicks)")
            XCTAssertNil(model.notice)

            let restarted: AppModel = AppModel(
                service: service, secrets: SecretStore(dataDirectory: directory, keychain: { _, _ in nil }), pgpKeys: store)
            await restarted.prepareEncryption()
            XCTAssertEqual(restarted.encryption.searchesEncryptedMail, clicks.last, "\(clicks)")
        }
    }

    /// A choice made while the one before is still being carried out holds
    /// after a quit: the quit waits for it a while, and the next launch gives
    /// it to the core when that was not enough.
    func testAQuitDoesNotLoseASearchChoice() async throws {
        for isOver in [true, false] {
            let (service, _, model) = await makeApp()
            let hold: HeldCall = HeldCall()
            let isFirst: LockedBox<Bool> = LockedBox(true)
            service.encryptionStore.beforeSearchChoice { _ in
                var waits: Bool = false
                isFirst.update { (waits, $0) = ($0, false) }
                if waits { hold.wait() }
            }
            model.setSearchEncryptedMail(true)
            await waitUntil { hold.isWaiting }
            model.setSearchEncryptedMail(false)
            if isOver {
                Task {
                    try? await Task.sleep(for: .milliseconds(50))
                    hold.release()
                }
            }
            let quit: QuitPreparation = await model.prepareForQuit(timeout: isOver ? .seconds(5) : .milliseconds(50))
            XCTAssertEqual(quit, .saved)
            XCTAssertEqual(service.encryptionStore.searchChoices, isOver ? [true, false] : [])

            // The core as the last run left it.
            let next: FakeMailService = isOver ? service : FakeMailService()
            if !isOver { try start(next, searching: true) }
            let restarted: AppModel = restart(over: next, after: model)
            await restarted.prepareEncryption()
            XCTAssertFalse(try next.storedSearchEncryptedMail(), "before any mail is shown")
            XCTAssertFalse(restarted.encryption.searchesEncryptedMail)
            await restarted.encryption.searchChoiceWriter?.value
            XCTAssertFalse(isOptOutNoted)
            hold.release()
            await model.encryption.searchChoiceWriter?.value
        }
    }

    /// A quit waits until turning the search on is stored too, as nothing notes that.
    func testAQuitWaitsUntilTheSearchIsOn() async throws {
        let (service, _, model) = await makeApp()
        let hold: HeldCall = HeldCall()
        service.encryptionStore.beforeSearchChoice { _ in hold.wait() }
        model.setSearchEncryptedMail(true)
        await waitUntil { hold.isWaiting }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            hold.release()
        }
        let quit: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(quit, .saved)
        XCTAssertTrue(try service.storedSearchEncryptedMail())
    }

    /// A launch waits until it is stored that the search is off, however long
    /// that takes: the core says it is off a moment before.
    func testALaunchWaitsUntilTheSearchIsStopped() async throws {
        let (service, _, model) = await makeApp()
        try start(service, searching: true)
        let hold: HeldCall = HeldCall()
        service.encryptionStore.beforeSearchChoice { _ in hold.wait() }
        optOut.note()
        let restarted: AppModel = restart(over: service, after: model)
        let isReady: LockedBox<Bool> = LockedBox(false)
        let launch: Task<Void, Never> = Task {
            await restarted.prepareEncryption()
            isReady.update { $0 = true }
        }
        await waitUntil { hold.isWaiting }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(service.searchEncryptedMail())
        XCTAssertTrue(try service.storedSearchEncryptedMail())
        XCTAssertFalse(isReady.value)
        hold.release()
        await launch.value
        XCTAssertFalse(try service.storedSearchEncryptedMail())
    }

    /// A choice to stop the search that the core could not store is tried
    /// again at each launch until it can, also when it failed during a quit;
    /// a later choice takes its place. One to start it is not.
    func testAFailedOptOutIsTriedAgainAtTheNextLaunch() async throws {
        let (service, _, model) = await makeApp()
        try start(service, searching: true)
        service.encryptionStore.beforeSearchChoice { _ in throw RimuError.Storage(message: "disk") }
        model.setSearchEncryptedMail(false)
        let quit: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(quit, .saved)
        XCTAssertTrue(service.searchEncryptedMail())
        XCTAssertTrue(isOptOutNoted)

        let second: AppModel = restart(over: service, after: model)
        await second.prepareEncryption()
        XCTAssertTrue(second.encryption.searchesEncryptedMail, "the checkbox shows what the core has")
        XCTAssertNotNil(second.notice)
        service.encryptionStore.beforeSearchChoice { _ in }
        let third: AppModel = restart(over: service, after: second)
        await third.prepareEncryption()
        XCTAssertFalse(service.searchEncryptedMail())
        XCTAssertFalse(third.encryption.searchesEncryptedMail)
        await third.encryption.searchChoiceWriter?.value
        XCTAssertFalse(isOptOutNoted)

        service.encryptionStore.beforeSearchChoice { _ in throw RimuError.Storage(message: "disk") }
        third.setSearchEncryptedMail(true)
        await third.encryption.searchChoiceWriter?.value
        XCTAssertFalse(isOptOutNoted)
    }

    /// An opt-out waits for the mail it was made for: another data directory
    /// opened with the same preferences keeps its own setting, and so it does
    /// when the search is turned on here.
    func testAWaitingSearchChoiceStaysWithItsMail() async throws {
        let other: URL = directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for choice in [true, false] {
            let (service, _, model) = await makeApp()
            try start(service, searching: !choice)
            let hold: HeldCall = HeldCall()
            service.encryptionStore.beforeSearchChoice { _ in hold.wait() }
            model.setSearchEncryptedMail(choice)
            await waitUntil { hold.isWaiting }

            let others: FakeMailService = FakeMailService()
            try start(others, searching: !choice)
            let elsewhere: AppModel = restart(over: others, after: model, in: other)
            await elsewhere.prepareEncryption()
            await elsewhere.encryption.searchChoiceWriter?.value
            XCTAssertEqual(try others.storedSearchEncryptedMail(), !choice)
            XCTAssertEqual(elsewhere.encryption.searchesEncryptedMail, !choice)
            XCTAssertEqual(isOptOutNoted, !choice)

            let again: FakeMailService = FakeMailService()
            try start(again, searching: true)
            let restarted: AppModel = restart(over: again, after: model)
            await restarted.prepareEncryption()
            await restarted.encryption.searchChoiceWriter?.value
            XCTAssertEqual(try again.storedSearchEncryptedMail(), choice)
            hold.release()
            await model.encryption.searchChoiceWriter?.value
        }
    }

    /// A data directory that takes no changes for a while: an opt-out the
    /// core stored meanwhile is not reversed by anything left in the
    /// directory, and one that cannot be taken back is reported.
    func testALockedFolderDoesNotReverseAnOptOut() async throws {
        let manager: FileManager = FileManager.default
        let file: URL = directory.appendingPathComponent(FilePendingSearchOptOut.fileName)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        for clicks in [[true, false], [false, true]] {
            let (service, _, model) = await makeApp()
            try start(service, searching: !clicks[0])
            let hold: HeldCall = HeldCall()
            service.encryptionStore.beforeSearchChoice { _ in hold.wait() }
            model.setSearchEncryptedMail(clicks[0])
            await waitUntil { hold.isWaiting }
            try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            model.setSearchEncryptedMail(clicks[1])
            hold.release()
            await model.encryption.searchChoiceWriter?.value
            XCTAssertEqual(try service.storedSearchEncryptedMail(), clicks[1])
            XCTAssertFalse(isOptOutNoted)
            XCTAssertNil(model.notice)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

            let restarted: AppModel = restart(over: service, after: model)
            await restarted.prepareEncryption()
            await restarted.encryption.searchChoiceWriter?.value
            XCTAssertEqual(try service.storedSearchEncryptedMail(), clicks[1], "\(clicks)")
            try? manager.removeItem(at: file)
        }

        let (service, _, model) = await makeApp()
        optOut.note()
        try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        model.setSearchEncryptedMail(true)
        await model.encryption.searchChoiceWriter?.value
        XCTAssertTrue(try service.storedSearchEncryptedMail())
        XCTAssertNotNil(model.notice, "the next launch turns it off again")
    }

    /// A quit before the core has the choice, while the data directory takes
    /// no new file: the next launch has it all the same, and for that
    /// directory only.
    func testAnOptOutSurvivesAQuitWithALockedFolder() async throws {
        let manager: FileManager = FileManager.default
        let other: URL = directory.appendingPathComponent("other")
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let (service, _, model) = await makeApp()
        try start(service, searching: true)
        let hold: HeldCall = HeldCall()
        service.encryptionStore.beforeSearchChoice { _ in hold.wait() }
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        model.setSearchEncryptedMail(false)
        await waitUntil { hold.isWaiting }
        let quit: QuitPreparation = await model.prepareForQuit(timeout: .milliseconds(100))
        XCTAssertEqual(quit, .saved)
        XCTAssertTrue(try service.storedSearchEncryptedMail())

        for (folder, isOn) in [(other, true), (directory, false)] {
            let next: FakeMailService = FakeMailService()
            try start(next, searching: true)
            let restarted: AppModel = restart(over: next, after: model, in: folder)
            await restarted.prepareEncryption()
            await restarted.encryption.searchChoiceWriter?.value
            XCTAssertEqual(try next.storedSearchEncryptedMail(), isOn)
        }
        XCTAssertFalse(isOptOutNoted)
        hold.release()
        await model.encryption.searchChoiceWriter?.value
    }

    /// A choice that fails does not touch a later one; when the last one
    /// fails, the checkbox shows what the core has, which is not always the
    /// opposite of the choice.
    func testAFailedSearchChoiceShowsWhatTheCoreHas() async throws {
        for (clicks, failing, holds) in [
            ([true, false], 0, false), ([true, false], 1, true), ([false, true], 0, true), ([false, true], 1, false),
            ([true], 0, false), ([false], 0, false),
        ] {
            let name: String = "\(clicks), \(failing) fails"
            try optOut.clear()
            let (service, _, model) = await makeApp()
            let hold: HeldCall = HeldCall()
            let count: LockedBox<Int> = LockedBox(0)
            service.encryptionStore.beforeSearchChoice { _ in
                var index: Int = 0
                count.update { (index, $0) = ($0, $0 + 1) }
                if index == 0 { hold.wait() }
                if index == failing { throw RimuError.Storage(message: "disk") }
            }
            model.setSearchEncryptedMail(clicks[0])
            await waitUntil { hold.isWaiting }
            clicks.dropFirst().forEach(model.setSearchEncryptedMail)
            hold.release()
            await model.encryption.searchChoiceWriter?.value

            XCTAssertEqual(service.encryptionStore.searchChoices, clicks, name)
            XCTAssertEqual(service.encryptionStore.searchChoice(), holds, name)
            XCTAssertEqual(model.encryption.searchesEncryptedMail, holds, name)
            XCTAssertEqual(model.notice != nil, failing == clicks.count - 1, name)
            XCTAssertEqual(isOptOutNoted, clicks.last == false && holds, name)
        }
    }

    /// Reading the keys again does not put the checkbox back: neither while a
    /// choice is being written, nor with what was read before it was made.
    func testReadingTheKeysAgainKeepsANewSearchChoice() async {
        let (service, _, model) = await makeApp()
        let hold: HeldCall = HeldCall()
        service.encryptionStore.beforeSearchChoice { _ in hold.wait() }
        model.setSearchEncryptedMail(true)
        await waitUntil { hold.isWaiting }
        await model.reloadEncryption()
        XCTAssertTrue(model.encryption.searchesEncryptedMail, "still being written")
        hold.release()
        await model.encryption.searchChoiceWriter?.value

        let reading: HeldCall = HeldCall()
        service.encryptionStore.afterReadingSearchChoice { reading.wait() }
        let reload: Task<Void, Never> = Task { await model.reloadEncryption() }
        await waitUntil { reading.isWaiting }
        service.encryptionStore.afterReadingSearchChoice(nil)
        model.setSearchEncryptedMail(false)
        await model.encryption.searchChoiceWriter?.value
        reading.release()
        await reload.value
        XCTAssertFalse(model.encryption.searchesEncryptedMail, "read before the choice was made")

        await model.reloadEncryption()
        XCTAssertEqual(model.encryption.searchesEncryptedMail, service.encryptionStore.searchChoice())
    }

    /// "Add Key…" shows Settings › Accounts on the account of the address.
    func testAddKeyOpensTheAccountsSettings() async {
        let opened: LockedBox<Int> = LockedBox(0)
        let (_, _, model) = await makeApp(openedSettings: opened)
        model.settings.select(.general)
        model.openEncryptionSettings(for: "Gleb@Fastmail.example")

        XCTAssertEqual(model.settings.pane, .accounts)
        XCTAssertEqual(model.settings.selectedAccountID, 2)
        XCTAssertEqual(opened.value, 1)
    }

    /// Opening the encryption popover closes the signature popover, and the other way round.
    func testTheLockAndTheSealShareOnePopover() {
        let reader: ReaderModel = ReaderModel(service: FakeMailService())
        reader.toggleEncryption(for: 7)
        XCTAssertEqual(reader.encryptionPopover, 7)
        reader.toggleSigning(for: 7)
        XCTAssertNil(reader.encryptionPopover)
        XCTAssertEqual(reader.signingPopover, 7)
        reader.toggleEncryption(for: 7)
        XCTAssertNil(reader.signingPopover)
        reader.toggleEncryption(for: 7)
        XCTAssertNil(reader.encryptionPopover, "a second click closes it")
        reader.toggleEncryption(for: 7)
        reader.closeEncryption()
        XCTAssertNil(reader.encryptionPopover)
    }
}
