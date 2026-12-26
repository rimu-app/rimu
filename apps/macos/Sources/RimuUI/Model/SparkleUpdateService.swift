#if !APP_STORE
import Foundation
import Sparkle

/// Updates through Sparkle: the feed and the public key come from
/// Info.plist (`SUFeedURL`, `SUPublicEDKey`), the update prompt is Sparkle's
/// standard window. Make one only where `UpdateFeed.isConfigured` says so:
/// Sparkle shows an error for a bundle it cannot update.
@MainActor
final class SparkleUpdateService: NSObject, UpdateService, SPUUpdaterDelegate {
    /// Sparkle's updater with its standard windows; set in `init`.
    private var controller: SPUStandardUpdaterController?
    /// Watches whether a check can be started.
    private var canCheckObservation: NSKeyValueObservation?
    /// Called when a value the app shows may have changed.
    var onChange: (@MainActor () -> Void)?

    /// Start the updater (its scheduled checks begin as Info.plist and the user's choice say).
    override init() {
        super.init()
        let controller: SPUStandardUpdaterController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates) { [weak self] _, _ in
            Task { @MainActor in self?.onChange?() }
        }
    }

    /// Whether a check can be started now.
    var canCheck: Bool {
        controller?.updater.canCheckForUpdates ?? false
    }

    /// When the feed was last read, if ever.
    var lastChecked: Date? {
        controller?.updater.lastUpdateCheckDate
    }

    /// Whether Sparkle checks on its schedule and installs what it finds without asking.
    var updatesAutomatically: Bool {
        get {
            guard let updater = controller?.updater else {
                return false
            }
            return updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
        }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            controller?.updater.automaticallyDownloadsUpdates = newValue
            onChange?()
        }
    }

    /// Look for a new version now; Sparkle shows what it found.
    func check() {
        controller?.updater.checkForUpdates()
    }

    /// A check ended (with or without an update): the last-checked time moved.
    ///
    /// - Parameters:
    ///   - updater: The updater.
    ///   - updateCheck: The kind of check.
    ///   - error: Why it failed, if it did.
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Task { @MainActor in self.onChange?() }
    }
}
#endif
