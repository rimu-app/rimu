import AppKit

/// Opens links and apps of the Mac.
@MainActor
protocol SystemOpener {
    /// Open a link in the app that handles it.
    ///
    /// - Parameter url: The link.
    /// - Throws: The system's error when nothing opened it.
    func open(_ url: URL) async throws

    /// Open an app, or bring it to the front.
    ///
    /// - Parameter bundleIdentifier: The app's identifier.
    /// - Throws: The system's error, also when there is no such app.
    func openApp(_ bundleIdentifier: String) async throws
}

/// Opens them through `NSWorkspace`.
@MainActor
struct WorkspaceOpener: SystemOpener {
    /// Open a link in the app that handles it.
    ///
    /// - Parameter url: The link.
    /// - Throws: The system's error when nothing opened it.
    func open(_ url: URL) async throws {
        _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Open an app, or bring it to the front.
    ///
    /// - Parameter bundleIdentifier: The app's identifier.
    /// - Throws: The system's error, also when there is no such app.
    func openApp(_ bundleIdentifier: String) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            throw CocoaError(.fileNoSuchFile)
        }
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// A place in one of Apple's apps that Rimu sends the user to. Apple
/// documents neither link, so when one is refused the app itself is opened.
enum SystemPlace: CaseIterable, Sendable {
    /// Mail › Settings › General, which has the menu "Default email reader".
    case mailGeneralSettings
    /// The updates in the App Store.
    case appStoreUpdates

    /// The link to the place.
    var link: String {
        switch self {
        case .mailGeneralSettings: return "mail-pref-pane://generalpref"
        case .appStoreUpdates: return "macappstore://showUpdatesPage"
        }
    }

    /// The identifier of the app the place is in.
    var appIdentifier: String {
        switch self {
        case .mailGeneralSettings: return "com.apple.mail"
        case .appStoreUpdates: return "com.apple.AppStore"
        }
    }

    /// Go there, or at least to the app.
    ///
    /// - Parameter opener: Opens links and apps.
    @MainActor
    func open(with opener: any SystemOpener = WorkspaceOpener()) async {
        do {
            guard let url = URL(string: link) else {
                throw CocoaError(.fileNoSuchFile)
            }
            try await opener.open(url)
        } catch {
            try? await opener.openApp(appIdentifier)
        }
    }
}
