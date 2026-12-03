import Foundation
import os

/// Removes the Spotlight entries the app made while it was called Shide.
///
/// Kitte fills Spotlight again under its own identity by itself (its index
/// starts empty, so `SpotlightCoordinator` feeds every message). The old
/// entries would stay behind as duplicates that open nothing. Kitte cannot
/// delete them: Core Spotlight lets only the identity that indexed an entry
/// remove it. The app bundle therefore carries a small tool signed with the
/// old identifier (`Contents/Helpers/kitte-legacy-spotlight`, see
/// package.sh); this runs it once, in the background.
public enum LegacySpotlightCleanup {
    /// Preference set once the tool ran and Spotlight accepted the request.
    static let doneKey: String = "migration.fromShide.spotlight"
    /// The tool's path inside the app bundle.
    static let toolPath: String = "Contents/Helpers/kitte-legacy-spotlight"

    /// Where the outcome is logged.
    private static let log: Logger = Logger(subsystem: LegacyMigration.bundleIdentifier, category: "migration")

    /// Run the tool unless it already succeeded. Returns at once; the tool
    /// runs on a background queue.
    ///
    /// - Parameters:
    ///   - preferences: Where "done" is noted.
    ///   - bundleURL: The app bundle.
    @MainActor
    public static func runIfNeeded(preferences: PreferenceStore, bundleURL: URL = Bundle.main.bundleURL) {
        guard let tool = toolIfNeeded(preferences: preferences, bundleURL: bundleURL) else {
            return
        }
        Task { @MainActor in
            let status: Int32? = try? await Background.run(qos: .utility) { try run(tool) }
            finish(status: status, preferences: preferences)
        }
    }

    /// The tool to run, if the cleanup is still owed and the bundle has it.
    ///
    /// - Parameters:
    ///   - preferences: Where "done" is noted.
    ///   - bundleURL: The app bundle.
    ///   - fileManager: The file manager to ask.
    /// - Returns: The tool's location, or `nil` when there is nothing to do (a development build has no tool).
    static func toolIfNeeded(preferences: PreferenceStore, bundleURL: URL, fileManager: FileManager = .default) -> URL? {
        guard preferences.object(forKey: doneKey) as? Bool != true else {
            return nil
        }
        let tool: URL = bundleURL.appendingPathComponent(toolPath, isDirectory: false)
        return fileManager.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    /// Note the outcome: done after exit status 0, otherwise tried again at the next launch.
    ///
    /// - Parameters:
    ///   - status: The tool's exit status, or `nil` when it could not be started.
    ///   - preferences: Where "done" is noted.
    static func finish(status: Int32?, preferences: PreferenceStore) {
        if status == 0 {
            preferences.set(true, forKey: doneKey)
            log.notice("Asked Spotlight to remove the entries made as Shide")
        } else {
            log.error("Removing Shide's Spotlight entries failed (status \(status.map(String.init) ?? "none")); trying again next launch")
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
