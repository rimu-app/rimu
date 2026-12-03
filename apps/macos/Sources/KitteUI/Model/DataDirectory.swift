import Foundation

/// Where the app keeps its data and how the core should be opened there.
public struct DataDirectory: Equatable, Sendable {
    /// Environment variable that overrides the data directory.
    public static let environmentKey: String = "KITTE_DATA"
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

    /// Resolve the data directory: `KITTE_DATA` when set and non-empty,
    /// otherwise `<Application Support>/Kitte`.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    /// - Returns: The resolved directory.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) -> DataDirectory {
        if let override = environment[environmentKey], !override.isEmpty {
            let expanded: String = (override as NSString).expandingTildeInPath
            return DataDirectory(url: URL(fileURLWithPath: expanded, isDirectory: true))
        }
        return DataDirectory(url: applicationSupport.appendingPathComponent("Kitte", isDirectory: true))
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
