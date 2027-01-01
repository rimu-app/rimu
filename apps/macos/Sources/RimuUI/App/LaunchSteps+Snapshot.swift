import Foundation
import RimuCore

extension LaunchSteps {
    /// The steps of a snapshot run (`DevSnapshot`): the same core and
    /// windows over a data directory made for the run, with preferences of
    /// its own, no credentials and none of the work the app does by itself
    /// (syncing, sending, live updates, downloads, lookups, indexing).
    ///
    /// - Parameters:
    ///   - preferences: The run's own preferences.
    ///   - environment: The process environment.
    ///   - applicationSupport: The user's Application Support directory.
    /// - Returns: The steps.
    static func snapshot(
        preferences: PreferenceStore, environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) -> LaunchSteps {
        LaunchSteps(
            prepare: {
                // Asked again, although the app asked first thing: nothing opens without it.
                if let reason = SnapshotMode.refusal(environment: environment, applicationSupport: applicationSupport) {
                    return .blocked(reason)
                }
                DisplayContrast.shared.followSystem()
                DevSnapshot.seedContrast(environment: environment)
                return .directory(DataDirectory.resolve(environment: environment, applicationSupport: applicationSupport))
            },
            open: { try RimuMailService.open(dataDirectory: $0, semantic: true, usesNetwork: false) },
            recover: { try recoverDataDirectory(dataDir: $0.path) },
            newestBackup: { newestReadableBackup(in: $0) },
            makeModel: { makeSnapshotModel(service: $0, directory: $1, preferences: preferences, environment: environment) })
    }

    /// Make the window model of a snapshot run, with the theme and text
    /// size its environment names.
    ///
    /// - Parameters:
    ///   - service: The open core.
    ///   - directory: Its data directory.
    ///   - preferences: The run's own preferences.
    ///   - environment: The process environment.
    /// - Returns: The model.
    private static func makeSnapshotModel(
        service: MailService, directory: DataDirectory, preferences: PreferenceStore, environment: [String: String]
    ) -> AppModel {
        // With sample activity the log is in memory, so the samples never
        // reach the data directory's activity.log.
        let activityStorage: ActivityLogStorage =
            DevSnapshot.activitySample(environment: environment) == nil
            ? FileActivityLogStorage(directory: directory.url) : MemoryActivityLogStorage()
        let model: AppModel = AppModel(
            service: service,
            secrets: .none(),
            openURL: { _ in },
            environment: .snapshot(preferences: preferences),
            activityStorage: activityStorage,
            storageStatsMemory: FileStorageStatsMemory(directory: directory.url),
            pendingSearchOptOut: FilePendingSearchOptOut(directory: directory.url, preferences: preferences),
            themesFolder: ThemeLibrary.folder(in: directory),
            pgpKeys: .none()
        )
        DevSnapshot.model = model
        DevSnapshot.seedThemes(model, environment: environment)
        DevSnapshot.seedTextSize(model, environment: environment)
        model.applyAppearance()
        return model
    }
}

extension SecretStore {
    /// A store that has no secret for anyone and keeps none: neither the
    /// Keychain nor the development files are touched (a snapshot run).
    ///
    /// - Returns: The store.
    static func none() -> SecretStore {
        // No development file can lie inside a device file.
        SecretStore(
            dataDirectory: URL(fileURLWithPath: "/dev/null"), writer: { _, _, _ in }, remover: { _, _ in }, keychain: { _, _ in nil })
    }
}
