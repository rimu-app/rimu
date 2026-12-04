import Foundation

/// Where the app keeps its data and how the core should be opened there.
public struct DataDirectory: Equatable, Sendable {
    /// Environment variable that overrides the data directory.
    public static let environmentKey: String = "RIMU_DATA"
    /// Directory of embedding models inside the data directory.
    public static let modelsDirectory: String = "models"

    /// The data directory.
    public let url: URL

    /// Create a value for a directory.
    ///
    /// - Parameter url: The data directory.
    public init(url: URL) {
        self.url = url
    }

    /// The directory named by the environment: `RIMU_DATA`, or the former
    /// `KITTE_DATA` and then `SHIDE_DATA` when that is not set.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The value, or `nil` when neither is set and non-empty.
    public static func override(in environment: [String: String]) -> String? {
        for key in [environmentKey] + LegacyMigration.formerNames.map(\.dataEnvironmentKey) {
            if let value = environment[key], !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Resolve the data directory: `RIMU_DATA` (or the former `KITTE_DATA`
    /// or `SHIDE_DATA`) when set and non-empty, otherwise
    /// `<Application Support>/Rimu`.
    ///
    /// The default directory takes over the one the app kept under a former
    /// name (`<Application Support>/Kitte`, or `Shide` when there is no
    /// `Kitte`): when Rimu's is absent or empty the old one is renamed, so
    /// this must run before the store opens. A directory named by the
    /// environment is used as it is.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    ///   - adopt: Moves the newest old directory into place and returns the one to open.
    /// - Returns: The resolved directory.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        adopt: (_ current: URL, _ legacy: [URL]) -> URL = LegacyMigration.adoptDataDirectory
    ) -> DataDirectory {
        if let override = override(in: environment) {
            let expanded: String = (override as NSString).expandingTildeInPath
            return DataDirectory(url: URL(fileURLWithPath: expanded, isDirectory: true))
        }
        let current: URL = applicationSupport.appendingPathComponent("Rimu", isDirectory: true)
        let legacy: [URL] = LegacyMigration.formerNames.map {
            applicationSupport.appendingPathComponent($0.name, isDirectory: true)
        }
        return DataDirectory(url: adopt(current, legacy))
    }

    /// Whether to open the core with semantic search: true when `<dataDir>/models` exists.
    ///
    /// - Parameter fileManager: The file manager to ask.
    /// - Returns: `true` when the models directory exists.
    public func wantsSemanticSearch(fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        let path: String = url.appendingPathComponent(Self.modelsDirectory, isDirectory: true).path
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
