import Foundation
import XCTest

@testable import RimuUI

/// The first launch after a rename (from Kitte, or straight from Shide):
/// settings, data directory, Keychain items and the Spotlight cleanup. Only scratch directories,
/// throwaway defaults domains and an in-memory Keychain are used.
final class LegacyMigrationTests: XCTestCase {
    /// A scratch Application Support directory, removed after each test.
    private var support: URL!
    /// Throwaway defaults domains: this app's, the one of its last former
    /// name and the one of the name before that.
    private var suiteName: String!
    private var legacySuiteName: String!
    private var olderSuiteName: String!
    /// The two former domains, newest first.
    private var legacySuiteNames: [String] { [legacySuiteName, olderSuiteName] }
    /// This app's settings.
    private var defaults: UserDefaults!

    /// Create the scratch directory and the defaults domains.
    override func setUpWithError() throws {
        let unique: String = UUID().uuidString
        support = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-migration-\(unique)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        suiteName = "test.rimu.migration.\(unique)"
        legacySuiteName = "test.kitte.migration.\(unique)"
        olderSuiteName = "test.shide.migration.\(unique)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    /// Remove the scratch directory and the defaults domains.
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: support)
        defaults.removePersistentDomain(forName: suiteName)
        defaults.removePersistentDomain(forName: legacySuiteName)
        defaults.removePersistentDomain(forName: olderSuiteName)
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

    /// Old settings come over once; values Rimu already has win; a key
    /// naming the old Swift module is renamed; the old domain is untouched.
    func testSettingsAreCopiedOnceWithoutOverwriting() {
        let composeFrame: String =
            "NSWindow Frame SwiftUI.WindowGroup<SwiftUI.PresentedWindowContent<Foundation.UUID, KitteUI.ComposeRoot>>-1-AppWindow-1"
        let legacy: [String: Any] = [
            "appearance.theme": "dark",
            "appearance.showsSnippets": false,
            "sidebar.expandedAccounts": [3, 4],
            "NSWindow Frame main": "10 20 1440 900 0 0 2560 1415 ",
            composeFrame: "1 2 3 4 0 0 5 6 ",
        ]
        defaults.setPersistentDomain(legacy, forName: legacySuiteName)
        defaults.set("light", forKey: "appearance.theme")

        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomains: legacySuiteNames), 4)
        XCTAssertEqual(defaults.string(forKey: "appearance.theme"), "light", "a value set in Rimu is kept")
        XCTAssertEqual(defaults.object(forKey: "appearance.showsSnippets") as? Bool, false)
        XCTAssertEqual(defaults.array(forKey: "sidebar.expandedAccounts") as? [Int], [3, 4])
        XCTAssertEqual(defaults.string(forKey: "NSWindow Frame main"), "10 20 1440 900 0 0 2560 1415 ")
        XCTAssertEqual(
            defaults.string(forKey: composeFrame.replacingOccurrences(of: "KitteUI", with: "RimuUI")),
            "1 2 3 4 0 0 5 6 ")
        XCTAssertNil(defaults.object(forKey: composeFrame))
        XCTAssertEqual(defaults.persistentDomain(forName: legacySuiteName)?.count, legacy.count, "the old settings stay")

        // A later launch copies nothing, also not what was removed since.
        defaults.removeObject(forKey: "appearance.showsSnippets")
        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomains: legacySuiteNames), 0)
        XCTAssertNil(defaults.object(forKey: "appearance.showsSnippets"))
    }

    /// An install that ran under both former names: the newer name's value
    /// wins, what only the older one has still comes over, its module name
    /// is renamed too, and the "done" notes of the earlier migration stay behind.
    func testSettingsComeFromBothFormerNamesNewestFirst() {
        defaults.setPersistentDomain(
            [
                "appearance.theme": "dark",
                "migration.fromShide.settings": true,
                "migration.fromShide.spotlight": true,
            ], forName: legacySuiteName)
        defaults.setPersistentDomain(
            [
                "appearance.theme": "light",
                "appearance.showsSnippets": false,
                "NSWindow Frame ShideUI.Old": "1 2 3 4 ",
            ], forName: olderSuiteName)

        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomains: legacySuiteNames), 3)
        XCTAssertEqual(defaults.string(forKey: "appearance.theme"), "dark", "the newer name's value wins")
        XCTAssertEqual(defaults.object(forKey: "appearance.showsSnippets") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "NSWindow Frame RimuUI.Old"), "1 2 3 4 ")
        XCTAssertNil(defaults.object(forKey: "migration.fromShide.settings"))
        XCTAssertNil(defaults.object(forKey: "migration.fromShide.spotlight"))
        XCTAssertTrue(defaults.bool(forKey: LegacyMigration.settingsDoneKey))
    }

    /// Without old settings nothing is copied and the step is still noted as done.
    func testNoOldSettings() {
        XCTAssertEqual(LegacyMigration.adoptSettings(into: defaults, legacyDomains: legacySuiteNames), 0)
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
        try makeDataDirectory("Kitte", containing: "old mail")

        let resolved: DataDirectory = DataDirectory.resolve(environment: [:], applicationSupport: support)
        XCTAssertEqual(resolved.url.lastPathComponent, "Rimu")
        XCTAssertEqual(mail(in: "Rimu"), "old mail")
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("Kitte").path))

        XCTAssertEqual(DataDirectory.resolve(environment: [:], applicationSupport: support), resolved)
        XCTAssertEqual(mail(in: "Rimu"), "old mail")
    }

    /// An empty Rimu directory gives way to the old one.
    func testAnEmptyNewDirectoryGivesWay() throws {
        try makeDataDirectory("Kitte", containing: "old mail")
        try FileManager.default.createDirectory(
            at: support.appendingPathComponent("Rimu"), withIntermediateDirectories: true)

        XCTAssertEqual(
            DataDirectory.resolve(environment: [:], applicationSupport: support).url.lastPathComponent, "Rimu")
        XCTAssertEqual(mail(in: "Rimu"), "old mail")
    }

    /// Two directories with data: Rimu's is used, neither is changed.
    func testBothDirectoriesWithDataAreLeftAlone() throws {
        try makeDataDirectory("Kitte", containing: "old mail")
        try makeDataDirectory("Rimu", containing: "new mail")

        XCTAssertEqual(
            DataDirectory.resolve(environment: [:], applicationSupport: support).url.lastPathComponent, "Rimu")
        XCTAssertEqual(mail(in: "Rimu"), "new mail")
        XCTAssertEqual(mail(in: "Kitte"), "old mail")
    }

    /// When the move fails the old directory stays in use, never an empty new one.
    func testAFailedMoveKeepsTheOldDirectory() throws {
        let legacy: URL = try makeDataDirectory("Kitte", containing: "old mail")
        // A file where Rimu's parent directory would be: the rename cannot work.
        let blocked: URL = support.appendingPathComponent("blocked")
        try "".write(to: blocked, atomically: true, encoding: .utf8)

        let used: URL = LegacyMigration.adoptDataDirectory(
            current: blocked.appendingPathComponent("Rimu"), legacy: [legacy])
        XCTAssertEqual(used.standardizedFileURL.path, legacy.standardizedFileURL.path)
        XCTAssertEqual(mail(in: "Kitte"), "old mail")
    }

    /// A directory named by the environment is used as it is and moves nothing;
    /// the old variables are read when the new one is not set.
    func testAnExplicitDirectoryMovesNothing() throws {
        try makeDataDirectory("Kitte", containing: "old mail")
        let moved: LockedBox<Int> = LockedBox(0)
        let adopt: (URL, [URL]) -> URL = { current, _ in
            moved.update { $0 += 1 }
            return current
        }

        XCTAssertEqual(
            DataDirectory.resolve(environment: ["RIMU_DATA": "/tmp/new"], applicationSupport: support, adopt: adopt)
                .url.path, "/tmp/new")
        for former in ["KITTE_DATA", "SHIDE_DATA"] {
            XCTAssertEqual(
                DataDirectory.resolve(environment: [former: "/tmp/old"], applicationSupport: support, adopt: adopt)
                    .url.path, "/tmp/old", former)
            XCTAssertEqual(
                DataDirectory.resolve(
                    environment: ["RIMU_DATA": "/tmp/new", former: "/tmp/old"], applicationSupport: support,
                    adopt: adopt
                ).url.path, "/tmp/new", former)
        }
        XCTAssertEqual(
            DataDirectory.resolve(
                environment: ["KITTE_DATA": "/tmp/newer", "SHIDE_DATA": "/tmp/older"], applicationSupport: support,
                adopt: adopt
            ).url.path, "/tmp/newer", "the newer former variable wins")
        XCTAssertEqual(moved.value, 0)
        XCTAssertEqual(mail(in: "Kitte"), "old mail")
        XCTAssertFalse(SpotlightIndex.wants(environment: ["SHIDE_DATA": "/tmp/old"], bundleIdentifier: "app.rimu.mail"))
        XCTAssertFalse(SpotlightIndex.wants(environment: ["KITTE_DATA": "/tmp/old"], bundleIdentifier: "app.rimu.mail"))
    }

    /// An install that never ran as Kitte is taken over from Shide.
    func testADirectoryFromTheOlderNameMovesToo() throws {
        try makeDataDirectory("Shide", containing: "oldest mail")

        XCTAssertEqual(
            DataDirectory.resolve(environment: [:], applicationSupport: support).url.lastPathComponent, "Rimu")
        XCTAssertEqual(mail(in: "Rimu"), "oldest mail")
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("Shide").path))
    }

    /// With a directory under each former name, the newer one is the mail
    /// the app last used: it moves, the older one is left alone.
    func testTheNewerFormerDirectoryIsTheOneMoved() throws {
        try makeDataDirectory("Kitte", containing: "newer mail")
        try makeDataDirectory("Shide", containing: "older mail")

        XCTAssertEqual(
            DataDirectory.resolve(environment: [:], applicationSupport: support).url.lastPathComponent, "Rimu")
        XCTAssertEqual(mail(in: "Rimu"), "newer mail")
        XCTAssertEqual(mail(in: "Shide"), "older mail")
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("Kitte").path))
    }

    /// The launch waits only when the former app that holds the data to move is running.
    func testARunningOldAppBlocksTheMove() throws {
        let everything: (String) -> Bool = { _ in true }
        XCTAssertNil(
            LegacyMigration.blockingLegacyApp(environment: [:], applicationSupport: support, isRunning: everything),
            "no old directory: nothing to wait for")
        try makeDataDirectory("Shide", containing: "oldest mail")
        XCTAssertEqual(
            LegacyMigration.blockingLegacyApp(environment: [:], applicationSupport: support, isRunning: everything)?
                .name, "Shide")
        XCTAssertNil(
            LegacyMigration.blockingLegacyApp(
                environment: [:], applicationSupport: support, isRunning: { $0 == "app.kitte.mail" }),
            "Kitte has no directory here, so it holds nothing this launch would move")
        try makeDataDirectory("Kitte", containing: "old mail")
        let blocking: LegacyMigration.FormerName? = LegacyMigration.blockingLegacyApp(
            environment: [:], applicationSupport: support, isRunning: { $0 == "app.kitte.mail" })
        XCTAssertEqual(blocking?.name, "Kitte")
        XCTAssertEqual(
            blocking.map(LegacyMigration.legacyAppRunningMessage), "Kitte is still open. Quit it, then open Rimu again.")
        XCTAssertNil(
            LegacyMigration.blockingLegacyApp(
                environment: [:], applicationSupport: support, isRunning: { $0 == "app.shide.mail" }),
            "the directory that moves is Kitte's")
        XCTAssertNil(
            LegacyMigration.blockingLegacyApp(environment: [:], applicationSupport: support, isRunning: { _ in false }))
        XCTAssertNil(
            LegacyMigration.blockingLegacyApp(
                environment: ["RIMU_DATA": "/tmp/other"], applicationSupport: support, isRunning: everything),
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
    /// item Rimu already has is not overwritten; a second run does nothing.
    func testKeychainItemsAreCopiedAndTheOldOnesStay() {
        let fake: FakeKeychain = FakeKeychain([
            "test.kitte|a@example.com": "secret-a",
            "test.kitte|b@example.com": "secret-b",
            "test.rimu|b@example.com": "newer-b",
            "other.service|c@example.com": "unrelated",
        ])
        let preferences: MemoryPreferences = MemoryPreferences()

        let copied: Int = LegacyMigration.adoptKeychainItemsIfNeeded(
            preferences: preferences, keychain: fake.keychain, service: "test.rimu", legacyServices: ["test.kitte", "test.shide"])
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(
            fake.items.value,
            [
                "test.kitte|a@example.com": "secret-a",
                "test.kitte|b@example.com": "secret-b",
                "test.rimu|a@example.com": "secret-a",
                "test.rimu|b@example.com": "newer-b",
                "other.service|c@example.com": "unrelated",
            ])

        fake.reads.update { $0.removeAll() }
        XCTAssertEqual(
            LegacyMigration.adoptKeychainItemsIfNeeded(
                preferences: preferences, keychain: fake.keychain, service: "test.rimu", legacyServices: ["test.kitte", "test.shide"]),
            0)
        XCTAssertEqual(fake.reads.value, [], "a later launch does not ask the Keychain again")
    }

    /// A refused prompt skips that item: the rest is copied, the launch goes
    /// on, and the item is asked for once, not in a loop.
    func testARefusedItemIsSkippedWithoutRetrying() {
        let fake: FakeKeychain = FakeKeychain([
            "test.kitte|a@example.com": "secret-a",
            "test.kitte|b@example.com": "secret-b",
        ])
        fake.refused.update { $0.insert("test.kitte|a@example.com") }
        let preferences: MemoryPreferences = MemoryPreferences()

        XCTAssertEqual(
            LegacyMigration.adoptKeychainItemsIfNeeded(
                preferences: preferences, keychain: fake.keychain, service: "test.rimu", legacyServices: ["test.kitte", "test.shide"]),
            1)
        XCTAssertNil(fake.items.value["test.rimu|a@example.com"])
        XCTAssertEqual(fake.items.value["test.rimu|b@example.com"], "secret-b")
        XCTAssertEqual(fake.reads.value.filter { $0 == "test.kitte|a@example.com" }.count, 1)
    }

    /// Sign-ins under both former services: the newer service's secret is
    /// taken for an account both have; an account only the older has comes too.
    func testKeychainItemsComeFromBothFormerServicesNewestFirst() {
        let fake: FakeKeychain = FakeKeychain([
            "test.kitte|a@example.com": "kitte-a",
            "test.shide|a@example.com": "shide-a",
            "test.shide|b@example.com": "shide-b",
        ])
        XCTAssertEqual(
            LegacyMigration.adoptKeychainItemsIfNeeded(
                preferences: MemoryPreferences(), keychain: fake.keychain, service: "test.rimu",
                legacyServices: ["test.kitte", "test.shide"]),
            2)
        XCTAssertEqual(fake.items.value["test.rimu|a@example.com"], "kitte-a")
        XCTAssertEqual(fake.items.value["test.rimu|b@example.com"], "shide-b")
        XCTAssertEqual(fake.items.value.count, 5, "the old items stay")
    }

    /// A lookup that finds the secret only under the old service returns it
    /// and stores a copy under the new one; the old item stays.
    func testSecretStoreFallsBackToTheOldServiceAndWritesThrough() {
        for legacyService in ["app.kitte.mail", "app.shide.mail"] {
            let fake: FakeKeychain = FakeKeychain(["\(legacyService)|me@example.com": "old-secret"])
            let keychain: LegacyMigration.Keychain = fake.keychain
            let store: SecretStore = SecretStore(
                dataDirectory: support, writer: keychain.write, remover: { _, _ in }, keychain: keychain.read)

            XCTAssertEqual(store.secret(for: "me@example.com"), "old-secret", legacyService)
            XCTAssertEqual(fake.items.value["app.rimu.mail|me@example.com"], "old-secret")
            XCTAssertEqual(fake.items.value["\(legacyService)|me@example.com"], "old-secret")

            fake.reads.update { $0.removeAll() }
            XCTAssertEqual(store.secret(for: "me@example.com"), "old-secret")
            XCTAssertEqual(fake.reads.value, ["app.rimu.mail|me@example.com"], "the old service is asked only once")
            XCTAssertNil(store.secret(for: "nobody@example.com"))
        }
    }

    /// With a secret under both former services, the newer one is returned.
    func testSecretStorePrefersTheNewerFormerService() {
        let fake: FakeKeychain = FakeKeychain([
            "app.shide.mail|me@example.com": "older-secret",
            "app.kitte.mail|me@example.com": "newer-secret",
        ])
        let store: SecretStore = SecretStore(
            dataDirectory: support, writer: fake.keychain.write, remover: { _, _ in }, keychain: fake.keychain.read)
        XCTAssertEqual(store.secret(for: "me@example.com"), "newer-secret")
        XCTAssertEqual(fake.items.value["app.rimu.mail|me@example.com"], "newer-secret")
    }

    /// A failed write-through still returns the secret.
    func testAFailedWriteThroughStillReturnsTheSecret() {
        let fake: FakeKeychain = FakeKeychain(["app.kitte.mail|me@example.com": "old-secret"])
        let store: SecretStore = SecretStore(
            dataDirectory: support,
            writer: { _, _, _ in throw SystemKeychain.WriteError(status: -1) },
            remover: { _, _ in }, keychain: fake.keychain.read)
        XCTAssertEqual(store.secret(for: "me@example.com"), "old-secret")
    }

    /// Removing an account deletes its secret under every service name.
    func testRemovingAnAccountDeletesEveryItem() throws {
        let removed: LockedBox<[String]> = LockedBox([])
        let store: SecretStore = SecretStore(
            dataDirectory: support, writer: { _, _, _ in },
            remover: { service, account in removed.update { $0.append("\(service)|\(account)") } },
            keychain: { _, _ in nil })
        try store.remove(for: "me@example.com")
        XCTAssertEqual(
            removed.value,
            ["app.rimu.mail|me@example.com", "app.kitte.mail|me@example.com", "app.shide.mail|me@example.com"])
    }

    // MARK: Theme files

    /// A theme file written while the app was called Kitte or Shide still
    /// imports; what is written today says `rimu_theme`.
    func testThemeFilesWithAnOldVersionKeyAreRead() throws {
        for key in ["kitte_theme", "shide_theme"] {
            let old: Data = Data(##"{"\##(key)": 1, "name": "Old", "light": {"bg/window": "#FFFFFF"}}"##.utf8)
            let theme: Theme = try ThemeFile.parse(old, origin: .imported(fileName: "old.json"))
            XCTAssertEqual(theme.name, "Old", key)

            let written: String = try XCTUnwrap(String(data: ThemeFile.serialize(theme), encoding: .utf8))
            XCTAssertTrue(written.contains("\"rimu_theme\""))
            XCTAssertFalse(written.contains("shide") || written.contains("kitte"))
            let newer: Data = Data(##"{"\##(key)": 2, "name": "Old", "light": {"bg/window": "#FFFFFF"}}"##.utf8)
            XCTAssertThrowsError(try ThemeFile.parse(newer, origin: .imported(fileName: "old.json")), key)
        }
    }

    // MARK: Spotlight

    /// Each former name's cleanup tool is run until it succeeds once, and
    /// only when the bundle has it; one name's outcome does not count for the other.
    func testSpotlightCleanupRunsUntilItSucceeds() throws {
        let preferences: MemoryPreferences = MemoryPreferences()
        let bundle: URL = support.appendingPathComponent("Rimu.app", isDirectory: true)
        XCTAssertEqual(LegacyMigration.formerNames.map(\.name), ["Kitte", "Shide"])
        XCTAssertEqual(
            LegacyMigration.formerNames.map(LegacySpotlightCleanup.toolPath),
            ["Contents/Helpers/rimu-legacy-spotlight-kitte", "Contents/Helpers/rimu-legacy-spotlight-shide"],
            "package.sh puts the tools at these paths")
        for former in LegacyMigration.formerNames {
            XCTAssertNil(
                LegacySpotlightCleanup.toolIfNeeded(for: former, preferences: preferences, bundleURL: bundle),
                "a development build has no tool")

            let tool: URL = bundle.appendingPathComponent(LegacySpotlightCleanup.toolPath(former))
            try FileManager.default.createDirectory(
                at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\nexit 0\n".write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
            XCTAssertEqual(
                LegacySpotlightCleanup.toolIfNeeded(for: former, preferences: preferences, bundleURL: bundle)?.path,
                tool.path)

            LegacySpotlightCleanup.finish(status: 1, for: former, preferences: preferences)
            LegacySpotlightCleanup.finish(status: nil, for: former, preferences: preferences)
            XCTAssertNotNil(
                LegacySpotlightCleanup.toolIfNeeded(for: former, preferences: preferences, bundleURL: bundle),
                "a failure is tried again")

            LegacySpotlightCleanup.finish(
                status: try LegacySpotlightCleanup.run(tool), for: former, preferences: preferences)
            XCTAssertNil(LegacySpotlightCleanup.toolIfNeeded(for: former, preferences: preferences, bundleURL: bundle))
        }
    }
}
