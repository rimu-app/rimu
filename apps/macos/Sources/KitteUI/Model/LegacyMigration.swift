import AppKit
import Foundation
import KitteCore
import os

/// Carries a user's data over from the app's former name, Shide (the name
/// until 2026-12-03), on the first launch as Kitte.
///
/// Three things are tied to the old name on a Mac: the data directory
/// (`Application Support/Shide`), the Keychain items (service
/// `app.shide.mail`) and the settings (the defaults domain of the old bundle
/// identifier). Each step can run any number of times; the old Keychain
/// items and the old settings file are left where they are. The fourth, the
/// old Spotlight entries, is `LegacySpotlightCleanup`.
///
/// Deliberately not carried over, because the old app never created them:
/// saved application state, WebKit website data, caches and HTTP storage
/// under the old bundle identifier. Notification permission belongs to the
/// bundle identifier, so macOS asks once again.
public enum LegacyMigration {
    /// The old bundle identifier: also the old Keychain service, defaults
    /// domain and code-signing identifier.
    public static let legacyBundleIdentifier: String = "app.shide.mail"
    /// The bundle identifier of the packaged app.
    public static let bundleIdentifier: String = "app.kitte.mail"
    /// The old name of the data directory inside Application Support.
    public static let legacyDirectoryName: String = "Shide"
    /// The old environment variable for the data directory, still read when
    /// `KITTE_DATA` is not set.
    public static let legacyDataEnvironmentKey: String = "SHIDE_DATA"
    /// Preference set once the old settings were copied.
    static let settingsDoneKey: String = "migration.fromShide.settings"
    /// Preference set once the old Keychain items were gone through.
    static let keychainDoneKey: String = "migration.fromShide.keychain"
    /// What the launch shows while the old app still has the data open.
    public static let legacyAppRunningMessage: String = "Shide is still open. Quit it, then open Kitte again."

    /// Where the steps are logged (`log show --predicate 'subsystem == "app.kitte.mail"'`).
    static let log: Logger = Logger(subsystem: bundleIdentifier, category: "migration")

    // MARK: Settings

    /// Copy the old app's settings into this app's, once. Call before the
    /// first window is made, so window positions come along too.
    ///
    /// Does nothing unless this is the packaged app (a `swift run` build or a
    /// test has another defaults domain and is left alone).
    ///
    /// - Parameters:
    ///   - defaults: This app's settings.
    ///   - bundleIdentifier: This process's bundle identifier.
    public static func adoptSettingsIfNeeded(
        defaults: UserDefaults = .standard, bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        guard bundleIdentifier == Self.bundleIdentifier else {
            return
        }
        let copied: Int = adoptSettings(into: defaults, legacyDomain: legacyBundleIdentifier)
        if copied > 0 {
            log.notice("Copied \(copied) settings from Shide")
        }
    }

    /// Copy the settings stored under a former defaults domain into a store,
    /// once per store.
    ///
    /// Keys the store already has are kept. The old domain is not changed.
    ///
    /// - Parameters:
    ///   - defaults: The settings to fill; also where "done" is noted.
    ///   - legacyDomain: The name of the former domain.
    /// - Returns: How many keys were copied (0 when this ran before).
    @discardableResult
    static func adoptSettings(into defaults: UserDefaults, legacyDomain: String) -> Int {
        guard !defaults.bool(forKey: settingsDoneKey) else {
            return 0
        }
        let legacy: [String: Any] = defaults.persistentDomain(forName: legacyDomain) ?? [:]
        let additions: [String: Any] = settingsToCopy(legacy: legacy, isSet: { defaults.object(forKey: $0) != nil })
        for (key, value) in additions {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: settingsDoneKey)
        return additions.count
    }

    /// The settings to take from the old app: every key this app has no
    /// value for yet.
    ///
    /// A key that names a Swift type of the old module (a window's saved
    /// frame is stored under its scene's type) is renamed to the new module.
    ///
    /// - Parameters:
    ///   - legacy: The old app's settings.
    ///   - isSet: Whether this app already has a value for a key.
    /// - Returns: The keys to set, with their values.
    static func settingsToCopy(legacy: [String: Any], isSet: (String) -> Bool) -> [String: Any] {
        var additions: [String: Any] = [:]
        for (key, value) in legacy {
            let renamed: String = key.replacingOccurrences(of: "ShideUI.", with: "KitteUI.")
            if !isSet(renamed) {
                additions[renamed] = value
            }
        }
        return additions
    }

    // MARK: Data directory

    /// Whether the launch must wait because the old app is running and
    /// still holds the data this launch would move.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    ///   - isLegacyAppRunning: Whether an app with the old bundle identifier runs.
    /// - Returns: `true` when the default directory is in use, the old one exists and the old app runs.
    public static func isBlockedByRunningLegacyApp(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        isLegacyAppRunning: () -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: legacyBundleIdentifier).isEmpty
        }
    ) -> Bool {
        guard DataDirectory.override(in: environment) == nil else {
            return false
        }
        let legacy: URL = applicationSupport.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        return isLegacyAppRunning()
    }

    /// Move the old data directory to the new name when the new one is
    /// absent or empty, through the core (the `kitte` CLI does the same).
    ///
    /// - Parameters:
    ///   - current: The directory under the current name.
    ///   - legacy: The directory under the old name.
    /// - Returns: The directory to open: the old one only when the move failed.
    @Sendable
    public static func adoptDataDirectory(current: URL, legacy: URL) -> URL {
        let adopted: AdoptedDataDirectory = adoptLegacyDataDirectory(current: current.path, legacy: legacy.path)
        switch adopted.adoption {
        case .nothingToAdopt:
            break
        case .moved:
            log.notice("Moved the data directory from Shide to Kitte")
        case .bothExist:
            log.notice("Both the Shide and the Kitte data directory hold data; using Kitte's and leaving Shide's alone")
        case .moveFailed:
            log.error("Could not move the Shide data directory, using it in place: \(adopted.detail, privacy: .public)")
        }
        return URL(fileURLWithPath: adopted.directory, isDirectory: true)
    }

    // MARK: Keychain

    /// The Keychain as the copy needs it; injected so tests never touch the real one.
    public struct Keychain: Sendable {
        /// The account names of every item of a service (asks for no secret, so never prompts).
        public var accounts: @Sendable (_ service: String) -> [String]
        /// Reads an item's secret; `nil` when absent or when the user refused.
        public var read: SecretStore.KeychainLookup
        /// Adds or updates an item.
        public var write: SecretStore.KeychainWriter

        /// The system Keychain.
        public static let system: Keychain = Keychain(
            accounts: SystemKeychain.genericPasswordAccounts,
            read: SystemKeychain.genericPassword,
            write: SystemKeychain.setGenericPassword)

        /// Create one from its three operations.
        ///
        /// - Parameters:
        ///   - accounts: Lists a service's account names.
        ///   - read: Reads a secret.
        ///   - write: Stores a secret.
        public init(
            accounts: @escaping @Sendable (_ service: String) -> [String],
            read: @escaping SecretStore.KeychainLookup,
            write: @escaping SecretStore.KeychainWriter
        ) {
            self.accounts = accounts
            self.read = read
            self.write = write
        }
    }

    /// Copy every sign-in the old app stored to this app's Keychain service,
    /// once. May block on a Keychain prompt (macOS asks before it lets Kitte
    /// read an item Shide made); call off the main thread.
    ///
    /// An item the user refuses, or that cannot be written, is skipped: the
    /// launch goes on, and `SecretStore` looks in the old service again when
    /// that account's sign-in is needed. Old items are never changed.
    ///
    /// - Parameters:
    ///   - preferences: Where "done" is noted.
    ///   - keychain: The Keychain.
    ///   - service: This app's service.
    ///   - legacyService: The old app's service.
    /// - Returns: How many items were copied.
    @discardableResult
    public static func adoptKeychainItemsIfNeeded(
        preferences: PreferenceStore,
        keychain: Keychain = .system,
        service: String = SecretStore.keychainService,
        legacyService: String = SecretStore.legacyKeychainService
    ) -> Int {
        guard preferences.object(forKey: keychainDoneKey) as? Bool != true else {
            return 0
        }
        var copied: Int = 0
        for account in keychain.accounts(legacyService) {
            if let existing = keychain.read(service, account), !existing.isEmpty {
                continue
            }
            guard let secret = keychain.read(legacyService, account), !secret.isEmpty else {
                log.notice("A Shide sign-in could not be read from the Keychain; it is looked up again when needed")
                continue
            }
            do {
                try keychain.write(service, account, secret)
                copied += 1
            } catch {
                log.error("A Shide sign-in could not be copied to Kitte's Keychain service")
            }
        }
        preferences.set(true, forKey: keychainDoneKey)
        if copied > 0 {
            log.notice("Copied \(copied) sign-ins from Shide's Keychain service")
        }
        return copied
    }
}
