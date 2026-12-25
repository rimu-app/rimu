import Foundation

/// What checks for, downloads and installs new versions of the app.
///
/// The app talks to this instead of to Sparkle, so the model and the views
/// can be tested and photographed without an updater
/// (`SparkleUpdateService` is the real one).
@MainActor
protocol UpdateService: AnyObject {
    /// Whether a check can be started now (none is running).
    var canCheck: Bool { get }
    /// When the feed was last read, if ever.
    var lastChecked: Date? { get }
    /// Whether new versions are looked for, downloaded and installed without asking.
    var updatesAutomatically: Bool { get set }
    /// Called on the main actor when any of the values above may have changed.
    var onChange: (@MainActor () -> Void)? { get set }

    /// Look for a new version now and show the result to the user.
    func check()
}

/// Whether this run of the app can update itself.
enum UpdateFeed {
    /// The Info.plist key of the appcast's address.
    static let feedKey: String = "SUFeedURL"
    /// The Info.plist key of the public key that updates are signed with.
    static let publicKeyKey: String = "SUPublicEDKey"

    /// Whether an updater may be started.
    ///
    /// - Parameters:
    ///   - info: The main bundle's Info.plist.
    ///   - bundleURL: The main bundle's location.
    ///   - environment: The process environment.
    /// - Returns: `true` for a packaged app (a `.app` bundle) whose
    ///   Info.plist names a feed and a public key, outside a snapshot run.
    ///   A development run (`swift run`, the tests) and a build packaged
    ///   before the key exists get `false` and never check.
    static func isConfigured(info: [String: Any], bundleURL: URL, environment: [String: String]) -> Bool {
        guard bundleURL.pathExtension == "app", !SnapshotMode.isOn(environment: environment) else {
            return false
        }
        let feed: String = (info[feedKey] as? String) ?? ""
        let key: String = (info[publicKeyKey] as? String) ?? ""
        return !feed.isEmpty && !key.isEmpty
    }
}
