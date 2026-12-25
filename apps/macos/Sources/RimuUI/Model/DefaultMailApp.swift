import AppKit
import Observation

/// The system's record of which app opens `mailto:` links.
@MainActor
protocol MailHandlerRegistry: AnyObject {
    /// The app that opens `mailto:` links now.
    ///
    /// - Returns: Its bundle's location, or `nil` when no app is registered.
    func defaultMailApp() -> URL?

    /// Make an app the one that opens `mailto:` links. macOS changes the
    /// mail app without asking (seen on macOS 27; it confirms a change of
    /// browser, not of mail app); should it ask and be refused, that is an error.
    ///
    /// - Parameter app: The app's bundle.
    func makeDefaultMailApp(_ app: URL) async throws
}

/// The registry of this Mac (Launch Services, through `NSWorkspace`).
@MainActor
final class SystemMailHandlerRegistry: MailHandlerRegistry {
    /// The `mailto:` scheme.
    static let scheme: String = "mailto"

    /// The app that opens `mailto:` links now.
    ///
    /// - Returns: Its bundle's location, or `nil` when no app is registered.
    func defaultMailApp() -> URL? {
        guard let probe = URL(string: "\(Self.scheme):") else {
            return nil
        }
        return NSWorkspace.shared.urlForApplication(toOpen: probe)
    }

    /// Ask Launch Services to open `mailto:` links with an app.
    ///
    /// - Parameter app: The app's bundle.
    func makeDefaultMailApp(_ app: URL) async throws {
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: Self.scheme)
    }
}

/// Whether Rimu is the Mac's mail app, and making it so (the "Default mail
/// app" row of Settings › General). Only a packaged app can be the default:
/// a development run has no bundle for the system to register.
@MainActor
@Observable
final class DefaultMailApp {
    /// The system's record.
    @ObservationIgnored private let registry: any MailHandlerRegistry
    /// This app's bundle, or `nil` in a run without one.
    @ObservationIgnored private let app: URL?
    /// Whether Rimu opens `mailto:` links now.
    private(set) var isDefault: Bool = false
    /// Whether a request to become the default is under way.
    private(set) var isChanging: Bool = false

    /// Create the model and read the current state.
    ///
    /// - Parameters:
    ///   - registry: The system's record.
    ///   - bundleURL: The running app's bundle location; anything that is
    ///     not a `.app` bundle counts as a run without one.
    init(registry: any MailHandlerRegistry, bundleURL: URL) {
        self.registry = registry
        self.app = bundleURL.pathExtension == "app" ? bundleURL : nil
        refresh()
    }

    /// The app's one model, made on first use: this Mac's registry and the
    /// main bundle, or in a snapshot run a sample that never touches the
    /// system (Rimu is the default there when
    /// `RIMU_SNAPSHOT_DEFAULT_MAIL=1`).
    static let shared: DefaultMailApp = makeShared()

    /// Build the app's model from the environment.
    ///
    /// - Returns: The sample in a snapshot run, else the live model.
    private static func makeShared() -> DefaultMailApp {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard SnapshotMode.isOn(environment: environment) else {
            return DefaultMailApp(registry: SystemMailHandlerRegistry(), bundleURL: Bundle.main.bundleURL)
        }
        let rimu: URL = URL(fileURLWithPath: "/Applications/Rimu.app")
        let registry: SampleMailHandlerRegistry = SampleMailHandlerRegistry()
        registry.current = environment["RIMU_SNAPSHOT_DEFAULT_MAIL"] == "1" ? rimu : nil
        return DefaultMailApp(registry: registry, bundleURL: rimu)
    }

    /// Whether this run has a bundle the system could register.
    var isPackaged: Bool {
        app != nil
    }

    /// Whether Rimu can be made the default from here.
    var canMakeDefault: Bool {
        app != nil && !isDefault && !isChanging
    }

    /// Read the system's record again (the user may have changed it elsewhere).
    func refresh() {
        guard let app, let current = registry.defaultMailApp() else {
            isDefault = false
            return
        }
        // Paths, so that a trailing slash or another spelling of the same bundle counts.
        isDefault = current.standardizedFileURL.resolvingSymlinksInPath().path == app.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Ask the system to open `mailto:` links with Rimu, then read the
    /// record again. Should macOS ask the user to confirm and they refuse, or
    /// the request fails, Rimu simply stays not the default.
    func makeDefault() async {
        guard let app, canMakeDefault else {
            return
        }
        isChanging = true
        try? await registry.makeDefaultMailApp(app)
        isChanging = false
        refresh()
    }
}

/// The registry of a snapshot run: held in memory, so that nothing a
/// snapshot does reaches the Mac's real default.
@MainActor
final class SampleMailHandlerRegistry: MailHandlerRegistry {
    /// The app that opens `mailto:` links in this run.
    var current: URL?

    /// The current app.
    ///
    /// - Returns: The app set in this run, if any.
    func defaultMailApp() -> URL? {
        current
    }

    /// Make an app the default, in memory only.
    ///
    /// - Parameter app: The app's bundle.
    func makeDefaultMailApp(_ app: URL) async throws {
        current = app
    }
}
