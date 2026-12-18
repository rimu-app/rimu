import Foundation
import Observation

/// Opens the core for the app and hands out the main window model.
@MainActor
@Observable
public final class AppLauncher {
    /// Where launching stands.
    public enum State {
        /// The core is opening.
        case opening
        /// The core is open.
        case ready(AppModel)
        /// The core could not be opened, with the reason.
        case failed(String)
    }

    /// Where launching stands.
    public private(set) var state: State = .opening
    /// Receives mail when the Mac wakes from sleep, once the core is open.
    @ObservationIgnored private var wakeObserver: WakeObserver?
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
        // First launch after a rename (from Kitte, or from Shide): the data
        // directory and the Keychain items move over before anything is opened.
        if let former = LegacyMigration.blockingLegacyApp() {
            state = .failed(LegacyMigration.legacyAppRunningMessage(former))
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
        do {
            // Always able to search by meaning; whether it does is the user's
            // choice and needs the model on disk (`AppModel.searchModelRound`).
            let service: RimuMailService = try await Background.run {
                try RimuMailService.open(dataDirectory: directory.url, semantic: true)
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
                storageStatsMemory: FileStorageStatsMemory(directory: directory.url),
                themesFolder: ThemeLibrary.folder(in: directory),
                pgpKeys: PgpKeyStore.live(dataDirectory: directory.url, environment: ProcessInfo.processInfo.environment)
            )
            // Increase Contrast, read before the first window draws and followed live.
            DisplayContrast.shared.followSystem()
            DevSnapshot.seedContrast()
            state = .ready(model)
            DevSnapshot.model = model
            DevSnapshot.seedThemes(model)
            DevSnapshot.seedTextSize(model)
            model.applyAppearance()
            RimuAppDelegate.prepareForQuit = { [weak model] in
                _ = await model?.prepareForQuit(timeout: RimuAppDelegate.quitTimeout)
            }
            RimuAppDelegate.openSpotlightItem = { [weak model] identifier in
                Task { await model?.openSpotlightItem(identifier) }
            }
            RimuAppDelegate.openMessageFile = { [weak model] url in
                Task { await model?.openMessageFile(url) }
            }
            RimuAppDelegate.openMailtoLink = { [weak model] link in
                model?.compose(mailto: link)
            }
            // What was connected before the sleep is usually dead after it: check everything at once.
            wakeObserver = WakeObserver { [weak model] in
                Task { await model?.receiveMail() }
            }
            await model.start()
            // Links that arrived before the accounts were read.
            model.openPendingMailtoLinks()
        } catch {
            state = .failed("Could not open \(directory.url.path): \(ErrorText.describe(error))")
        }
    }
}
