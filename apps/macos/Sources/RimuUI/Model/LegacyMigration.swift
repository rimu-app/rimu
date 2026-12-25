import AppKit
import Foundation
import RimuCore
import os

/// Carries a user's data over from the app's former names, Kitte (the name
/// until 2026-12-04) and Shide (until 2026-12-03), on the first launch as
/// Rimu.
///
/// Three things are tied to a former name on a Mac: the data directory
/// (`Application Support/Kitte`), the Keychain items (service
/// `app.kitte.mail`) and the settings (the defaults domain of the old bundle
/// identifier). Each step can run any number of times; the old Keychain
/// items and the old settings file are left where they are. The fourth, the
/// old Spotlight entries, is `LegacySpotlightCleanup`. An install that never
/// ran as Kitte is taken over from Shide in the same way.
///
/// Deliberately not carried over, because the old app never created them:
/// saved application state, WebKit website data, caches and HTTP storage
/// under the old bundle identifier. Notification permission belongs to the
/// bundle identifier, so macOS asks once again.
public enum LegacyMigration {
    /// One name the app had before.
    public struct FormerName: Equatable, Sendable {
        /// The name as shown, also the name of its data directory inside
        /// Application Support.
        public let name: String
        /// Its bundle identifier: also its Keychain service, defaults domain
        /// and code-signing identifier.
        public let bundleIdentifier: String
        /// Its environment variable for the data directory.
        public let dataEnvironmentKey: String
        /// The Swift module of its interface, which prefixes type names in
        /// some settings keys.
        public let uiModule: String
    }

    /// Every former name, newest first. Wherever several are looked at, the
    /// newest that has something wins.
    public static let formerNames: [FormerName] = [
        FormerName(
            name: "Kitte", bundleIdentifier: "app.kitte.mail", dataEnvironmentKey: "KITTE_DATA", uiModule: "KitteUI"),
        FormerName(
            name: "Shide", bundleIdentifier: "app.shide.mail", dataEnvironmentKey: "SHIDE_DATA", uiModule: "ShideUI"),
    ]
    /// The bundle identifier of the packaged app.
    public static let bundleIdentifier: String = "app.rimu.mail"
    /// The Swift module of the interface today.
    static let uiModule: String = "RimuUI"
    /// Preference set once the old settings were copied.
    static let settingsDoneKey: String = "migration.toRimu.settings"
    /// Preference set once the old Keychain items were gone through.
    static let keychainDoneKey: String = "migration.toRimu.keychain"
    /// What every "done" note of a migration starts with, under this name
    /// and the former ones. Such keys are never copied from old settings: a
    /// step finished under a former name says nothing about this one.
    static let doneKeyPrefix: String = "migration."

    /// What the launch shows while a former app still has the data open.
    ///
    /// - Parameter former: The app that is open.
    /// - Returns: The message.
    public static func legacyAppRunningMessage(_ former: FormerName) -> String {
        "\(former.name) is still open. Quit it, then open Rimu again."
    }

    /// Where the steps are logged (`log show --predicate 'subsystem == "app.rimu.mail"'`).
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
        let copied: Int = adoptSettings(into: defaults, legacyDomains: formerNames.map(\.bundleIdentifier))
        if copied > 0 {
            log.notice("Copied \(copied) settings from the app's former name")
        }
    }

    /// Copy the settings stored under former defaults domains into a store,
    /// once per store.
    ///
    /// Keys the store already has are kept, so of two former domains with
    /// the same key the first one's value is taken. The old domains are not
    /// changed.
    ///
    /// - Parameters:
    ///   - defaults: The settings to fill; also where "done" is noted.
    ///   - legacyDomains: The names of the former domains, newest first.
    /// - Returns: How many keys were copied (0 when this ran before).
    @discardableResult
    static func adoptSettings(into defaults: UserDefaults, legacyDomains: [String]) -> Int {
        guard !defaults.bool(forKey: settingsDoneKey) else {
            return 0
        }
        var copied: Int = 0
        for legacyDomain in legacyDomains {
            let legacy: [String: Any] = defaults.persistentDomain(forName: legacyDomain) ?? [:]
            let additions: [String: Any] = settingsToCopy(legacy: legacy, isSet: { defaults.object(forKey: $0) != nil })
            for (key, value) in additions {
                defaults.set(value, forKey: key)
            }
            copied += additions.count
        }
        defaults.set(true, forKey: settingsDoneKey)
        return copied
    }

    /// The settings to take from the old app: every key this app has no
    /// value for yet.
    ///
    /// A key that names a Swift type of a former module (a window's saved
    /// frame is stored under its scene's type) is renamed to the new module.
    /// The "done" notes of earlier migrations are left behind.
    ///
    /// - Parameters:
    ///   - legacy: The old app's settings.
    ///   - isSet: Whether this app already has a value for a key.
    /// - Returns: The keys to set, with their values.
    static func settingsToCopy(legacy: [String: Any], isSet: (String) -> Bool) -> [String: Any] {
        var additions: [String: Any] = [:]
        for (key, value) in legacy where !key.hasPrefix(doneKeyPrefix) {
            var renamed: String = key
            for former in formerNames {
                renamed = renamed.replacingOccurrences(of: "\(former.uiModule).", with: "\(uiModule).")
            }
            if !isSet(renamed) {
                additions[renamed] = value
            }
        }
        return additions
    }

    // MARK: Data directory

    /// The former app the launch must wait for, because it is running and
    /// still holds the data this launch would move.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    ///   - isRunning: Whether an app with a bundle identifier runs.
    /// - Returns: The former app that runs while the default directory is in
    ///   use and the directory this launch would move is its own; `nil`
    ///   when the launch can go on.
    public static func blockingLegacyApp(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        isRunning: (_ bundleIdentifier: String) -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
    ) -> FormerName? {
        guard DataDirectory.override(in: environment) == nil else {
            return nil
        }
        // The directory that would move is the newest former one that exists.
        let owner: FormerName? = formerNames.first { former in
            let legacy: URL = applicationSupport.appendingPathComponent(former.name, isDirectory: true)
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
        guard let owner, isRunning(owner.bundleIdentifier) else {
            return nil
        }
        return owner
    }

    /// Move the data directory of a former name to the new name when the new
    /// one is absent or empty, through the core (the `rimu` CLI does the
    /// same).
    ///
    /// - Parameters:
    ///   - current: The directory under the current name.
    ///   - legacy: The directories under the former names, newest first; the
    ///     first that exists is the one moved.
    /// - Returns: The directory to open: a former one only when the move failed.
    @Sendable
    public static func adoptDataDirectory(current: URL, legacy: [URL]) -> URL {
        let adopted: AdoptedDataDirectory = adoptLegacyDataDirectory(current: current.path, legacy: legacy.map(\.path))
        switch adopted.adoption {
        case .nothingToAdopt:
            break
        case .moved:
            log.notice("Moved the data directory from the app's former name to Rimu")
        case .bothExist:
            log.notice("A former data directory and Rimu's both hold data; using Rimu's and leaving the other alone")
        case .moveFailed:
            log.error("Could not move the former data directory, using it in place: \(adopted.detail, privacy: .public)")
        }
        return URL(fileURLWithPath: adopted.directory, isDirectory: true)
    }

    // MARK: Keychain

    /// The Keychain as the copy needs it; injected so tests never touch the real one.
    public struct Keychain: Sendable {
        /// The account names of every item of a service (asks for no secret, so never prompts).
        public var accounts: @Sendable (_ service: String) -> [String]
        /// Reads an item's secret; `nil` when absent, an error when it cannot be read or the user refused.
        public var read: SecretStore.KeychainLookup
        /// Adds or updates an item.
        public var write: SecretStore.KeychainWriter

        /// The system Keychain.
        public static let system: Keychain = Keychain(
            accounts: SystemKeychain.genericPasswordAccounts,
            read: SystemKeychain.genericPasswordIfPresent,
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

    /// Copy every sign-in the app stored under its former names to this
    /// app's Keychain service, once. May block on a Keychain prompt (macOS
    /// asks before it lets Rimu read an item Kitte or Shide made); call off
    /// the main thread.
    ///
    /// An item the user refuses, or that cannot be written, is skipped: the
    /// launch goes on, and `SecretStore` looks in the old service again when
    /// that account's sign-in is needed. Old items are never changed.
    ///
    /// - Parameters:
    ///   - preferences: Where "done" is noted.
    ///   - keychain: The Keychain.
    ///   - service: This app's service.
    ///   - legacyServices: The former services, newest first; an account
    ///     found under an earlier one is not taken from a later one.
    /// - Returns: How many items were copied.
    @discardableResult
    public static func adoptKeychainItemsIfNeeded(
        preferences: PreferenceStore,
        keychain: Keychain = .system,
        service: String = SecretStore.keychainService,
        legacyServices: [String] = SecretStore.legacyKeychainServices
    ) -> Int {
        guard preferences.object(forKey: keychainDoneKey) as? Bool != true else {
            return 0
        }
        var copied: Int = 0
        for legacyService in legacyServices {
            for account in keychain.accounts(legacyService) {
                do {
                    if let existing = try keychain.read(service, account), !existing.isEmpty {
                        continue
                    }
                } catch {
                    log.notice("Rimu's own sign-in could not be read from the Keychain; it is left as it is")
                    continue
                }
                guard let secret = try? keychain.read(legacyService, account), !secret.isEmpty else {
                    log.notice("A former sign-in could not be read from the Keychain; it is looked up again when needed")
                    continue
                }
                do {
                    try keychain.write(service, account, secret)
                    copied += 1
                } catch {
                    log.error("A former sign-in could not be copied to Rimu's Keychain service")
                }
            }
        }
        preferences.set(true, forKey: keychainDoneKey)
        if copied > 0 {
            log.notice("Copied \(copied) sign-ins from the app's former Keychain services")
        }
        return copied
    }
}
