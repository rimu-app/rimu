import Foundation
import Observation

/// Opens the core for the app and hands out the main window model.
@MainActor
@Observable
public final class AppLauncher {
    /// Where launching stands.
    public enum State {
        /// The core is opening (loading the embedding model can take a while).
        case opening
        /// The core is open.
        case ready(AppModel)
        /// The core could not be opened, with the reason.
        case failed(String)
    }

    /// Where launching stands.
    public private(set) var state: State = .opening
    /// Whether `launch()` already ran.
    @ObservationIgnored private var hasLaunched: Bool = false

    /// Create a launcher.
    public init() {}

    /// The main window model once the core is open.
    public var model: AppModel? {
        switch state {
        case .ready(let model):
            return model
        case .opening, .failed:
            return nil
        }
    }

    /// Open the core in the data directory (off the main thread) and start the
    /// window model. Runs once; later calls do nothing.
    public func launch() async {
        guard !hasLaunched else {
            return
        }
        hasLaunched = true
        // First launch after the rename from Shide: the data directory and
        // the Keychain items move over before anything is opened.
        guard !LegacyMigration.isBlockedByRunningLegacyApp() else {
            state = .failed(LegacyMigration.legacyAppRunningMessage)
            return
        }
        let directory: DataDirectory = DataDirectory.resolve()
        if SpotlightIndex.wants(
            environment: ProcessInfo.processInfo.environment, bundleIdentifier: Bundle.main.bundleIdentifier)
        {
            // Only the packaged app on its own data: development runs leave the Keychain and Spotlight alone.
            _ = try? await Background.run { LegacyMigration.adoptKeychainItemsIfNeeded(preferences: UserDefaults.standard) }
            LegacySpotlightCleanup.runIfNeeded(preferences: UserDefaults.standard)
        }
        let semantic: Bool = directory.wantsSemanticSearch()
        do {
            let service: KitteMailService = try await Background.run {
                try KitteMailService.open(dataDirectory: directory.url, semantic: semantic)
            }
            // A snapshot with sample activity keeps the log in memory, so the
            // samples never reach the data directory's activity.log.
            let activityStorage: ActivityLogStorage =
                DevSnapshot.activitySample() == nil
                ? FileActivityLogStorage(directory: directory.url) : MemoryActivityLogStorage()
            let model: AppModel = AppModel(
                service: service,
                secrets: SecretStore(dataDirectory: directory.url),
                environment: .live(),
                activityStorage: activityStorage,
                themesFolder: ThemeLibrary.folder(in: directory)
            )
            state = .ready(model)
            DevSnapshot.model = model
            DevSnapshot.seedThemes(model)
            model.applyAppearance()
            KitteAppDelegate.prepareForQuit = { [weak model] in
                _ = await model?.prepareForQuit(timeout: KitteAppDelegate.quitTimeout)
            }
            KitteAppDelegate.openSpotlightItem = { [weak model] identifier in
                Task { await model?.openSpotlightItem(identifier) }
            }
            await model.start()
        } catch {
            state = .failed("Could not open \(directory.url.path): \(ErrorText.describe(error))")
        }
    }
}
