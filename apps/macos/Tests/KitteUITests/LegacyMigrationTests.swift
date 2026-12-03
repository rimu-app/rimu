import Foundation
import XCTest

@testable import KitteUI

/// The first launch after the rename from Shide: settings, data directory,
/// Keychain items and the Spotlight cleanup. Only scratch directories,
/// throwaway defaults domains and an in-memory Keychain are used.
final class LegacyMigrationTests: XCTestCase {
    /// A scratch Application Support directory, removed after each test.
    private var support: URL!
    /// Throwaway defaults domains: this app's and the old app's.
    private var suiteName: String!
    private var legacySuiteName: String!
    /// This app's settings.
    private var defaults: UserDefaults!

    /// Create the scratch directory and the defaults domains.
    override func setUpWithError() throws {
        let unique: String = UUID().uuidString
        support = FileManager.default.temporaryDirectory.appendingPathComponent("kitte-migration-\(unique)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        suiteName = "test.kitte.migration.\(unique)"
        legacySuiteName = "test.shide.migration.\(unique)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    /// Remove the scratch directory and both defaults domains.
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: support)
        defaults.removePersistentDomain(forName: suiteName)
        defaults.removePersistentDomain(forName: legacySuiteName)
    }

    /// A directory under the scratch Application Support, with one file in it.
    ///
    /// - Parameters:
    ///   - name: The directory's name.
    ///   - text: The file's contents.
    /// - Returns: The directory.
    @discardableResult
    private func makeDataDirectory(_ name: String, containing text: String) throws -> URL {
        let directory: URL = support.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("store"), withIntermediateDirectories: true)
        try text.write(to: directory.appendingPathComponent("store/mail"), atomically: true, encoding: .utf8)
        return directory
    }

    /// The contents of the file `makeDataDirectory` wrote.
    ///
    /// - Parameter name: The directory's name.
    /// - Returns: The text, or `nil` when the file is not there.
    private func mail(in name: String) -> String? {
        try? String(contentsOf: support.appendingPathComponent(name).appendingPathComponent("store/mail"), encoding: .utf8)
    }

    // MARK: Settings

    /// Old settings come over once; values Kitte already has win; a key
    /// naming the old Swift module is renamed; the old domain is untouched.
    func testSettingsAreCopiedOnceWithoutOverwriting() {
        let composeFrame: String =
            "NSWindow Frame SwiftUI.WindowGroup<SwiftUI.PresentedWindowContent<Foundation.UUID, ShideUI.ComposeRoot>>-1-AppWindow-1"
        let legacy: [String: Any] = [
            "appearance.theme": "dark",
            "appearance.showsSnippets": false,
            "sidebar.expandedAccounts": [3, 4],
            "NSWindow Frame main": "10 20 1440 900 0 0 2560 1415 ",
            composeFrame: "1 2 3 4 0 0 5 6 ",
        ]
        defaults.setPersistentDomain(legacy, forName: legacySuiteName)
        defaults.set("light", forKey: "appearance.theme")

        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomain: legacySuiteName), 4)
        XCTAssertEqual(defaults.string(forKey: "appearance.theme"), "light", "a value set in Kitte is kept")
        XCTAssertEqual(defaults.object(forKey: "appearance.showsSnippets") as? Bool, false)
        XCTAssertEqual(defaults.array(forKey: "sidebar.expandedAccounts") as? [Int], [3, 4])
        XCTAssertEqual(defaults.string(forKey: "NSWindow Frame main"), "10 20 1440 900 0 0 2560 1415 ")
        XCTAssertEqual(
            defaults.string(forKey: composeFrame.replacingOccurrences(of: "ShideUI", with: "KitteUI")),
            "1 2 3 4 0 0 5 6 ")
        XCTAssertNil(defaults.object(forKey: composeFrame))
        XCTAssertEqual(defaults.persistentDomain(forName: legacySuiteName)?.count, legacy.count, "the old settings stay")

        // A later launch copies nothing, also not what was removed since.
        defaults.removeObject(forKey: "appearance.showsSnippets")
        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomain: legacySuiteName), 0)
        XCTAssertNil(defaults.object(forKey: "appearance.showsSnippets"))
    }

    /// Without old settings nothing is copied and the step is still noted as done.
    func testNoOldSettings() {
        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomain: legacySuiteName), 0)
        XCTAssertTrue(defaults.bool(forKey: LegacyMigration.settingsDoneKey))
    }

    /// Only the packaged app copies settings: a test or `swift run` process is left alone.
    func testSettingsAreLeftAloneOutsideThePackagedApp() {
        LegacyMigration.adoptSettingsIfNeeded(defaults: defaults, bundleIdentifier: nil)
        LegacyMigration.adoptSettingsIfNeeded(defaults: defaults, bundleIdentifier: "com.apple.dt.xctest.tool")
        XCTAssertFalse(defaults.bool(forKey: LegacyMigration.settingsDoneKey))
    }

    // MARK: Data directory

    /// The old directory is renamed whole; resolving again changes nothing.
    func testTheOldDataDirectoryMovesToTheNewName() throws {
        try makeDataDirectory("Shide", containing: "old mail")

        let resolved: DataDirectory = DataDirectory.resolve(environment: [:], applicationSupport: support)
        XCTAssertEqual(resolved.url.lastPathComponent, "Kitte")
        XCTAssertEqual(mail(in: "Kitte"), "old mail")
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("Shide").path))

        XCTAssertEqual(DataDirectory.resolve(environment: [:], applicationSupport: support), resolved)
        XCTAssertEqual(mail(in: "Kitte"), "old mail")
    }

    /// An empty Kitte directory gives way to the old one.
    func testAnEmptyNewDirectoryGivesWay() throws {
        try makeDataDirectory("Shide", containing: "old mail")
        try FileManager.default.createDirectory(
            at: support.appendingPathComponent("Kitte"), withIntermediateDirectories: true)

        XCTAssertEqual(
            DataDirectory.resolve(environment: [:], applicationSupport: support).url.lastPathComponent, "Kitte")
        XCTAssertEqual(mail(in: "Kitte"), "old mail")
    }

    /// Two directories with data: Kitte's is used, neither is changed.
    func testBothDirectoriesWithDataAreLeftAlone() throws {
        try makeDataDirectory("Shide", containing: "old mail")
        try makeDataDirectory("Kitte", containing: "new mail")

        XCTAssertEqual(
            DataDirectory.resolve(environment: [:], applicationSupport: support).url.lastPathComponent, "Kitte")
        XCTAssertEqual(mail(in: "Kitte"), "new mail")
        XCTAssertEqual(mail(in: "Shide"), "old mail")
    }

    /// When the move fails the old directory stays in use, never an empty new one.
    func testAFailedMoveKeepsTheOldDirectory() throws {
        let legacy: URL = try makeDataDirectory("Shide", containing: "old mail")
        // A file where Kitte's parent directory would be: the rename cannot work.
        let blocked: URL = support.appendingPathComponent("blocked")
        try "".write(to: blocked, atomically: true, encoding: .utf8)

        let used: URL = LegacyMigration.adoptDataDirectory(
            current: blocked.appendingPathComponent("Kitte"), legacy: legacy)
        XCTAssertEqual(used.standardizedFileURL.path, legacy.standardizedFileURL.path)
        XCTAssertEqual(mail(in: "Shide"), "old mail")
    }

    /// A directory named by the environment is used as it is and moves nothing;
    /// the old variable is read when the new one is not set.
    func testAnExplicitDirectoryMovesNothing() throws {
        try makeDataDirectory("Shide", containing: "old mail")
        let moved: LockedBox<Int> = LockedBox(0)
        let adopt: (URL, URL) -> URL = { current, _ in
            moved.update { $0 += 1 }
            return current
        }

        XCTAssertEqual(
            DataDirectory.resolve(environment: ["KITTE_DATA": "/tmp/new"], applicationSupport: support, adopt: adopt)
                .url.path, "/tmp/new")
        XCTAssertEqual(
            DataDirectory.resolve(environment: ["SHIDE_DATA": "/tmp/old"], applicationSupport: support, adopt: adopt)
                .url.path, "/tmp/old")
        XCTAssertEqual(
            DataDirectory.resolve(
                environment: ["KITTE_DATA": "/tmp/new", "SHIDE_DATA": "/tmp/old"], applicationSupport: support,
                adopt: adopt
            ).url.path, "/tmp/new")
        XCTAssertEqual(moved.value, 0)
        XCTAssertEqual(mail(in: "Shide"), "old mail")
        XCTAssertFalse(SpotlightIndex.wants(environment: ["SHIDE_DATA": "/tmp/old"], bundleIdentifier: "app.kitte.mail"))
    }

    /// The launch waits only when the old app runs and still holds the data to move.
    func testARunningOldAppBlocksTheMove() throws {
        let running: () -> Bool = { true }
        XCTAssertFalse(
            LegacyMigration.isBlockedByRunningLegacyApp(
                environment: [:], applicationSupport: support, isLegacyAppRunning: running),
            "no old directory: nothing to wait for")
        try makeDataDirectory("Shide", containing: "old mail")
        XCTAssertTrue(
            LegacyMigration.isBlockedByRunningLegacyApp(
                environment: [:], applicationSupport: support, isLegacyAppRunning: running))
        XCTAssertFalse(
            LegacyMigration.isBlockedByRunningLegacyApp(
                environment: [:], applicationSupport: support, isLegacyAppRunning: { false }))
        XCTAssertFalse(
            LegacyMigration.isBlockedByRunningLegacyApp(
                environment: ["KITTE_DATA": "/tmp/other"], applicationSupport: support, isLegacyAppRunning: running),
            "another data directory is not affected")
    }

    // MARK: Keychain

    /// An in-memory Keychain: items by "service|account", accounts whose
    /// read the user refuses, and a log of the reads.
    private final class FakeKeychain: @unchecked Sendable {
        /// The items.
        let items: LockedBox<[String: String]>
        /// "service|account" keys that cannot be read (a refused prompt).
        let refused: LockedBox<Set<String>> = LockedBox([])
        /// Every read, as "service|account".
        let reads: LockedBox<[String]> = LockedBox([])

        /// Create one with items.
        ///
        /// - Parameter items: The items by "service|account".
        init(_ items: [String: String]) {
            self.items = LockedBox(items)
        }

        /// The operations over this Keychain.
        var keychain: LegacyMigration.Keychain {
            LegacyMigration.Keychain(
                accounts: { service in
                    self.items.value.keys.filter { $0.hasPrefix("\(service)|") }
                        .map { String($0.dropFirst(service.count + 1)) }.sorted()
                },
                read: { service, account in
                    let key: String = "\(service)|\(account)"
                    self.reads.update { $0.append(key) }
                    return self.refused.value.contains(key) ? nil : self.items.value[key]
                },
                write: { service, account, secret in
                    self.items.update { $0["\(service)|\(account)"] = secret }
                })
        }
    }

    /// Every old item is copied under the same account; old items stay; an
    /// item Kitte already has is not overwritten; a second run does nothing.
    func testKeychainItemsAreCopiedAndTheOldOnesStay() {
        let fake: FakeKeychain = FakeKeychain([
            "test.shide|a@example.com": "secret-a",
            "test.shide|b@example.com": "secret-b",
            "test.kitte|b@example.com": "newer-b",
            "other.service|c@example.com": "unrelated",
        ])
        let preferences: MemoryPreferences = MemoryPreferences()

        let copied: Int = LegacyMigration.adoptKeychainItemsIfNeeded(
            preferences: preferences, keychain: fake.keychain, service: "test.kitte", legacyService: "test.shide")
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(
            fake.items.value,
            [
                "test.shide|a@example.com": "secret-a",
                "test.shide|b@example.com": "secret-b",
                "test.kitte|a@example.com": "secret-a",
                "test.kitte|b@example.com": "newer-b",
                "other.service|c@example.com": "unrelated",
            ])

        fake.reads.update { $0.removeAll() }
        XCTAssertEqual(
            LegacyMigration.adoptKeychainItemsIfNeeded(
                preferences: preferences, keychain: fake.keychain, service: "test.kitte", legacyService: "test.shide"),
            0)
        XCTAssertEqual(fake.reads.value, [], "a later launch does not ask the Keychain again")
    }

    /// A refused prompt skips that item: the rest is copied, the launch goes
    /// on, and the item is asked for once, not in a loop.
    func testARefusedItemIsSkippedWithoutRetrying() {
        let fake: FakeKeychain = FakeKeychain([
            "test.shide|a@example.com": "secret-a",
            "test.shide|b@example.com": "secret-b",
        ])
        fake.refused.update { $0.insert("test.shide|a@example.com") }
        let preferences: MemoryPreferences = MemoryPreferences()

        XCTAssertEqual(
            LegacyMigration.adoptKeychainItemsIfNeeded(
                preferences: preferences, keychain: fake.keychain, service: "test.kitte", legacyService: "test.shide"),
            1)
        XCTAssertNil(fake.items.value["test.kitte|a@example.com"])
        XCTAssertEqual(fake.items.value["test.kitte|b@example.com"], "secret-b")
        XCTAssertEqual(fake.reads.value.filter { $0 == "test.shide|a@example.com" }.count, 1)
    }

    /// A lookup that finds the secret only under the old service returns it
    /// and stores a copy under the new one; the old item stays.
    func testSecretStoreFallsBackToTheOldServiceAndWritesThrough() {
        let fake: FakeKeychain = FakeKeychain(["app.shide.mail|me@example.com": "old-secret"])
        let keychain: LegacyMigration.Keychain = fake.keychain
        let store: SecretStore = SecretStore(
            dataDirectory: support, writer: keychain.write, remover: { _, _ in }, keychain: keychain.read)

        XCTAssertEqual(store.secret(for: "me@example.com"), "old-secret")
        XCTAssertEqual(fake.items.value["app.kitte.mail|me@example.com"], "old-secret")
        XCTAssertEqual(fake.items.value["app.shide.mail|me@example.com"], "old-secret")

        fake.reads.update { $0.removeAll() }
        XCTAssertEqual(store.secret(for: "me@example.com"), "old-secret")
        XCTAssertEqual(fake.reads.value, ["app.kitte.mail|me@example.com"], "the old service is asked only once")
        XCTAssertNil(store.secret(for: "nobody@example.com"))
    }

    /// A failed write-through still returns the secret.
    func testAFailedWriteThroughStillReturnsTheSecret() {
        let fake: FakeKeychain = FakeKeychain(["app.shide.mail|me@example.com": "old-secret"])
        let store: SecretStore = SecretStore(
            dataDirectory: support,
            writer: { _, _, _ in throw SystemKeychain.WriteError(status: -1) },
            remover: { _, _ in }, keychain: fake.keychain.read)
        XCTAssertEqual(store.secret(for: "me@example.com"), "old-secret")
    }

    /// Removing an account deletes its secret under both service names.
    func testRemovingAnAccountDeletesBothItems() throws {
        let removed: LockedBox<[String]> = LockedBox([])
        let store: SecretStore = SecretStore(
            dataDirectory: support, writer: { _, _, _ in },
            remover: { service, account in removed.update { $0.append("\(service)|\(account)") } },
            keychain: { _, _ in nil })
        try store.remove(for: "me@example.com")
        XCTAssertEqual(removed.value, ["app.kitte.mail|me@example.com", "app.shide.mail|me@example.com"])
    }

    // MARK: Theme files

    /// A theme file written while the app was called Shide still imports;
    /// what is written today says `kitte_theme`.
    func testThemeFilesWithTheOldVersionKeyAreRead() throws {
        let old: Data = Data(##"{"shide_theme": 1, "name": "Old", "light": {"bg/window": "#FFFFFF"}}"##.utf8)
        let theme: Theme = try ThemeFile.parse(old, origin: .imported(fileName: "old.json"))
        XCTAssertEqual(theme.name, "Old")

        let written: String = try XCTUnwrap(String(data: ThemeFile.serialize(theme), encoding: .utf8))
        XCTAssertTrue(written.contains("\"kitte_theme\""))
        XCTAssertFalse(written.contains("shide"))
        let newer: Data = Data(##"{"shide_theme": 2, "name": "Old", "light": {"bg/window": "#FFFFFF"}}"##.utf8)
        XCTAssertThrowsError(try ThemeFile.parse(newer, origin: .imported(fileName: "old.json")))
    }

    // MARK: Spotlight

    /// The cleanup tool is run until it succeeds once, and only when the bundle has it.
    func testSpotlightCleanupRunsUntilItSucceeds() throws {
        let preferences: MemoryPreferences = MemoryPreferences()
        let bundle: URL = support.appendingPathComponent("Kitte.app", isDirectory: true)
        XCTAssertNil(
            LegacySpotlightCleanup.toolIfNeeded(preferences: preferences, bundleURL: bundle),
            "a development build has no tool")

        let tool: URL = bundle.appendingPathComponent(LegacySpotlightCleanup.toolPath)
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(
            LegacySpotlightCleanup.toolIfNeeded(preferences: preferences, bundleURL: bundle)?.path, tool.path)

        LegacySpotlightCleanup.finish(status: 1, preferences: preferences)
        LegacySpotlightCleanup.finish(status: nil, preferences: preferences)
        XCTAssertNotNil(
            LegacySpotlightCleanup.toolIfNeeded(preferences: preferences, bundleURL: bundle),
            "a failure is tried again")

        LegacySpotlightCleanup.finish(status: try LegacySpotlightCleanup.run(tool), preferences: preferences)
        XCTAssertNil(LegacySpotlightCleanup.toolIfNeeded(preferences: preferences, bundleURL: bundle))
    }
}
