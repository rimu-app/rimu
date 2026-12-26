import Foundation

/// Where the app keeps its data.
public struct DataDirectory: Equatable, Sendable {
    /// Environment variable that overrides the data directory.
    public static let environmentKey: String = "RIMU_DATA"

    /// The data directory.
    public let url: URL

    /// Create a value for a directory.
    ///
    /// - Parameter url: The data directory.
    public init(url: URL) {
        self.url = url
    }

    /// The directory named by the environment (`RIMU_DATA`).
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The value, or `nil` when it is not set or empty.
    public static func override(in environment: [String: String]) -> String? {
        guard let value = environment[environmentKey], !value.isEmpty else {
            return nil
        }
        return value
    }

    /// Resolve the data directory: `RIMU_DATA` when set and non-empty,
    /// otherwise `<Application Support>/Rimu`.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    /// - Returns: The resolved directory.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) -> DataDirectory {
        if let override = override(in: environment) {
            let expanded: String = (override as NSString).expandingTildeInPath
            return DataDirectory(url: URL(fileURLWithPath: expanded, isDirectory: true))
        }
        return DataDirectory(url: applicationSupport.appendingPathComponent("Rimu", isDirectory: true))
    }
}
