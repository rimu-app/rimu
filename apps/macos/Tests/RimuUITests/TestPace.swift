import Foundation

/// Time limits for a developer's Mac and for GitHub's, which are several
/// times slower and stall now and then. A limit that says how quick the app
/// has to be stays strict on the first and only catches a hang on the second.
enum TestPace {
    /// Whether the tests run on GitHub, which sets `CI`.
    static let isOnGitHub: Bool = ProcessInfo.processInfo.environment["CI"] != nil

    /// Choose the limit for the Mac the tests run on.
    ///
    /// - Parameters:
    ///   - seconds: The limit on a developer's Mac, in seconds.
    ///   - onGitHub: The limit on GitHub's, in seconds.
    /// - Returns: The limit, in seconds.
    static func limit(_ seconds: TimeInterval, onGitHub: TimeInterval) -> TimeInterval {
        isOnGitHub ? onGitHub : seconds
    }
}
