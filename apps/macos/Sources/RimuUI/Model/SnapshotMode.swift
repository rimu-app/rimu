import Foundation

/// Whether this run of the app photographs itself (`RIMU_SNAPSHOT_DIR`, see
/// `DevSnapshot`), and what keeps such a run apart from the app in daily
/// use: preferences of its own in memory, no credentials, no service that
/// reaches out (`LaunchSteps.snapshot`), and a refusal to open the app's
/// own data directory.
public enum SnapshotMode {
    /// Environment variable that names the folder for the pictures and so
    /// turns a run into a snapshot run.
    static let directoryKey: String = "RIMU_SNAPSHOT_DIR"

    /// Whether a process is a snapshot run.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: `true` when `RIMU_SNAPSHOT_DIR` is set and not empty.
    public static func isOn(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[directoryKey].map { !$0.isEmpty } ?? false
    }

    /// The preferences of this process when it is a snapshot run: empty at
    /// launch and gone when it quits. `nil` in every other run, which means
    /// the user's own (`UserDefaults.standard`).
    @MainActor public static let preferences: UserDefaults? = isOn() ? MemoryDefaults() : nil

    /// Why a snapshot run may not start. It needs a data directory made for
    /// it: the sample states change what they show, and a copy of the mail
    /// is the only thing they may change.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    /// - Returns: The reason, or `nil` when the run may start (or is no snapshot run).
    static func refusal(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) -> String? {
        guard isOn(environment: environment) else {
            return nil
        }
        let hint: String = "Set \(DataDirectory.environmentKey) to an empty directory, or to a copy of the data."
        guard let named = DataDirectory.override(in: environment) else {
            return "A snapshot run (\(directoryKey)) does not open the app's own data directory. \(hint)"
        }
        let directory: URL = URL(fileURLWithPath: (named as NSString).expandingTildeInPath, isDirectory: true)
        let names: [String] = ["Rimu"] + LegacyMigration.formerNames.map(\.name)
        let own: [URL] = names.map { applicationSupport.appendingPathComponent($0, isDirectory: true) }
        guard own.contains(where: { isSame(directory, orInside: $0) }) else {
            return nil
        }
        return "A snapshot run (\(directoryKey)) does not open the app's own data directory, \(directory.path). \(hint)"
    }

    /// End the process when it is a snapshot run that may not start, with
    /// the reason on standard error. Call before anything else is read.
    public static func exitIfRefused() {
        guard let reason = refusal() else {
            return
        }
        FileHandle.standardError.write(Data("Rimu: \(reason)\n".utf8))
        exit(EX_USAGE)
    }

    /// Whether a directory is another one or lies inside it, whatever the
    /// spelling: symbolic links, letter case and a second path to the same
    /// directory do not hide it.
    ///
    /// - Parameters:
    ///   - directory: The directory asked about.
    ///   - other: The one it is compared with.
    /// - Returns: `true` when opening `directory` would open something of `other`.
    private static func isSame(_ directory: URL, orInside other: URL) -> Bool {
        let outer: URL = other.standardizedFileURL.resolvingSymlinksInPath()
        var step: URL = directory.standardizedFileURL.resolvingSymlinksInPath()
        while true {
            if step.path.compare(outer.path, options: .caseInsensitive) == .orderedSame || isSameFile(step, outer) {
                return true
            }
            guard step.pathComponents.count > 1 else {
                return false
            }
            step.deleteLastPathComponent()
        }
    }

    /// Whether two paths lead to one file on disk.
    ///
    /// - Parameters:
    ///   - first: A path.
    ///   - second: Another path.
    /// - Returns: `false` also when either does not exist.
    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        var one: stat = stat()
        var two: stat = stat()
        guard stat(first.path, &one) == 0, stat(second.path, &two) == 0 else {
            return false
        }
        return one.st_dev == two.st_dev && one.st_ino == two.st_ino
    }
}
