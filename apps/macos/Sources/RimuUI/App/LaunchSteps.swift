import Foundation
import RimuCore

/// What launching asks of the core and the system, so that tests can start
/// the launcher on a fake core or in a temporary directory.
@MainActor
struct LaunchSteps {
    /// What happened before the core is opened.
    enum Preparation {
        /// The data directory to open.
        case directory(DataDirectory)
        /// Rimu cannot start now, with the reason.
        case blocked(String)
    }

    /// Get everything ready and find the data directory.
    var prepare: () async -> Preparation
    /// Open the core in a directory. Blocks; throws `OpenError`.
    var open: @Sendable (URL) throws -> MailService
    /// Replace the damaged database of a directory. Blocks; throws `BackupFailure`.
    var recover: @Sendable (URL) throws -> RecoveryResult
    /// When the newest automatic backup of a directory that can be read was
    /// made. Blocks.
    var newestBackup: @Sendable (URL) -> Date?
    /// Make the window model over an open core.
    var makeModel: (MailService, DataDirectory) -> AppModel
    /// Load the model and start its syncing.
    var start: (AppModel) async -> Void = { await $0.start() }
}

extension LaunchSteps {
    /// The real steps.
    static var live: LaunchSteps {
        LaunchSteps(
            prepare: prepareLive,
            // Always able to search by meaning; whether it does is the user's
            // choice and needs the model on disk (`AppModel.searchModelRound`).
            open: { try RimuMailService.open(dataDirectory: $0, semantic: true) },
            recover: { try recoverDataDirectory(dataDir: $0.path) },
            newestBackup: newestReadableBackup,
            makeModel: makeLiveModel)
    }

    /// When the newest automatic backup that is whole was made: the one a
    /// recovery takes. Reads the files; call off the main thread.
    ///
    /// - Parameter directory: The data directory; it need not be open.
    /// - Returns: The time, or `nil` when there is no good backup.
    nonisolated static func newestReadableBackup(in directory: URL) -> Date? {
        automaticBackups(dataDir: directory.path).first { (try? backupSummary(path: $0.path)) != nil }?.date
    }

    /// Move over what a former name of the app left, resolve the data
    /// directory and read Increase Contrast before the first window draws.
    ///
    /// - Returns: The directory, or why Rimu cannot start.
    private static func prepareLive() async -> Preparation {
        // First launch after a rename (from Kitte, or from Shide): the data
        // directory and the Keychain items move over before anything is opened.
        if let former = LegacyMigration.blockingLegacyApp() {
            return .blocked(LegacyMigration.legacyAppRunningMessage(former))
        }
        let directory: DataDirectory = DataDirectory.resolve()
        if SpotlightIndex.wants(
            environment: ProcessInfo.processInfo.environment, bundleIdentifier: Bundle.main.bundleIdentifier)
        {
            // Only the packaged app on its own data: development runs leave the Keychain and Spotlight alone.
            _ = try? await Background.run { LegacyMigration.adoptKeychainItemsIfNeeded(preferences: UserDefaults.standard) }
            LegacySpotlightCleanup.runIfNeeded(preferences: UserDefaults.standard)
        }
        // Read before the first window draws and followed live.
        DisplayContrast.shared.followSystem()
        DevSnapshot.seedContrast()
        return .directory(directory)
    }

    /// Make the window model with the system's pieces, and its theme.
    ///
    /// - Parameters:
    ///   - service: The open core.
    ///   - directory: Its data directory.
    /// - Returns: The model.
    private static func makeLiveModel(service: MailService, directory: DataDirectory) -> AppModel {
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
        DevSnapshot.model = model
        DevSnapshot.seedThemes(model)
        DevSnapshot.seedTextSize(model)
        model.applyAppearance()
        return model
    }
}
