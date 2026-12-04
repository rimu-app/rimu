import Foundation
import os

/// Removes the Spotlight entries the app made while it was called Kitte and
/// Shide.
///
/// Rimu fills Spotlight again under its own identity by itself (its index
/// starts empty, so `SpotlightCoordinator` feeds every message). The old
/// entries would stay behind as duplicates that open nothing. Rimu cannot
/// delete them: Core Spotlight lets only the identity that indexed an entry
/// remove it. The app bundle therefore carries, for each former name, a copy
/// of a small tool signed with that name's identifier
/// (`Contents/Helpers/rimu-legacy-spotlight-kitte` and `…-shide`, see
/// package.sh); this runs each once, in the background.
public enum LegacySpotlightCleanup {
    /// Preference set once a former name's tool ran and Spotlight accepted
    /// the request.
    ///
    /// - Parameter former: The former name.
    /// - Returns: The preference key.
    static func doneKey(_ former: LegacyMigration.FormerName) -> String {
        "migration.toRimu.spotlight.\(former.bundleIdentifier)"
    }

    /// The path, inside the app bundle, of the tool signed as a former name.
    ///
    /// - Parameter former: The former name.
    /// - Returns: The path relative to the bundle.
    static func toolPath(_ former: LegacyMigration.FormerName) -> String {
        "Contents/Helpers/rimu-legacy-spotlight-\(former.name.lowercased())"
    }

    /// Where the outcome is logged.
    private static let log: Logger = Logger(subsystem: LegacyMigration.bundleIdentifier, category: "migration")

    /// Run each former name's tool unless it already succeeded. Returns at
    /// once; the tools run on a background queue.
    ///
    /// - Parameters:
    ///   - preferences: Where "done" is noted.
    ///   - bundleURL: The app bundle.
    @MainActor
    public static func runIfNeeded(preferences: PreferenceStore, bundleURL: URL = Bundle.main.bundleURL) {
        for former in LegacyMigration.formerNames {
            guard let tool = toolIfNeeded(for: former, preferences: preferences, bundleURL: bundleURL) else {
                continue
            }
            Task { @MainActor in
                let status: Int32? = try? await Background.run(qos: .utility) { try run(tool) }
                finish(status: status, for: former, preferences: preferences)
            }
        }
    }

    /// The tool to run for a former name, if its cleanup is still owed and
    /// the bundle has it.
    ///
    /// - Parameters:
    ///   - former: The former name.
    ///   - preferences: Where "done" is noted.
    ///   - bundleURL: The app bundle.
    ///   - fileManager: The file manager to ask.
    /// - Returns: The tool's location, or `nil` when there is nothing to do (a development build has no tool).
    static func toolIfNeeded(
        for former: LegacyMigration.FormerName, preferences: PreferenceStore, bundleURL: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        guard preferences.object(forKey: doneKey(former)) as? Bool != true else {
            return nil
        }
        let tool: URL = bundleURL.appendingPathComponent(toolPath(former), isDirectory: false)
        return fileManager.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    /// Note the outcome: done after exit status 0, otherwise tried again at the next launch.
    ///
    /// - Parameters:
    ///   - status: The tool's exit status, or `nil` when it could not be started.
    ///   - former: The former name whose tool ran.
    ///   - preferences: Where "done" is noted.
    static func finish(status: Int32?, for former: LegacyMigration.FormerName, preferences: PreferenceStore) {
        if status == 0 {
            preferences.set(true, forKey: doneKey(former))
            log.notice("Asked Spotlight to remove the entries made as \(former.name, privacy: .public)")
        } else {
            log.error(
                "Removing \(former.name, privacy: .public)'s Spotlight entries failed (status \(status.map(String.init) ?? "none", privacy: .public)); trying again next launch"
            )
        }
    }

    /// Run the tool and wait for it.
    ///
    /// - Parameter tool: The executable.
    /// - Returns: Its exit status.
    /// - Throws: When it cannot be started.
    @Sendable
    static func run(_ tool: URL) throws -> Int32 {
        let process: Process = Process()
        process.executableURL = tool
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
