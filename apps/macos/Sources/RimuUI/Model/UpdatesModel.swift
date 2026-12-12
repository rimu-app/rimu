import Foundation
import Observation

/// What the app shows about updating itself: the "Check for Updates…" menu
/// item and the two rows that end Settings › General (Figma "Settings ·
/// General, updates"). Without an update service (a development run, a
/// build without the public key) nothing can be checked and both controls
/// are disabled.
@MainActor
@Observable
public final class UpdatesModel {
    /// The app's one model, made on first use: the real updater in a packaged
    /// app, a fixed sample in a snapshot run, none otherwise.
    public static let shared: UpdatesModel = makeShared()

    /// The updater, if this run has one.
    @ObservationIgnored private let service: (any UpdateService)?
    /// The app's version ("1.0"), if the bundle has one.
    let version: String?
    /// The app's build number ("160"), if the bundle has one.
    let build: String?
    /// Whether a check can be started now.
    public private(set) var canCheck: Bool = false
    /// When the feed was last read, if ever.
    private(set) var lastChecked: Date?
    /// Whether new versions are installed without asking.
    private(set) var updatesAutomatically: Bool = true

    /// Create the model.
    ///
    /// - Parameters:
    ///   - service: The updater, or `nil` where the app cannot update itself.
    ///   - version: The app's version, if known.
    ///   - build: The app's build number, if known.
    init(service: (any UpdateService)?, version: String?, build: String?) {
        self.service = service
        self.version = version
        self.build = build
        service?.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    /// Whether this run can update itself.
    var isAvailable: Bool {
        service != nil
    }

    /// Look for a new version now; the updater shows what it found.
    public func check() {
        service?.check()
    }

    /// Switch automatic updates on or off.
    ///
    /// - Parameter isOn: Whether new versions are looked for and installed without asking.
    func setUpdatesAutomatically(_ isOn: Bool) {
        guard let service else {
            return
        }
        service.updatesAutomatically = isOn
        refresh()
    }

    /// The version row's label: "Rimu 1.0 (160) · Last checked today at
    /// 14:05", the date as the Mac formats it (a relative day in lower case,
    /// as it stands inside the line); without the last part before
    /// the first check, and without the numbers a development run lacks.
    ///
    /// - Parameter locale: The locale to format the date in.
    /// - Returns: The label.
    func versionLine(locale: Locale = .current) -> String {
        var name: String = "Rimu"
        if let version {
            name += " \(version)"
        }
        if let build {
            name += " (\(build))"
        }
        guard let lastChecked else {
            return name
        }
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let plain: String = formatter.string(from: lastChecked)
        formatter.doesRelativeDateFormatting = true
        var shown: String = formatter.string(from: lastChecked)
        if shown != plain {
            // A relative day ("Today at 14:05") stands inside the sentence here.
            shown = shown.prefix(1).lowercased() + shown.dropFirst()
        }
        return "\(name) · Last checked \(shown)"
    }

    /// Read the updater's values again.
    private func refresh() {
        guard let service else {
            return
        }
        canCheck = service.canCheck
        lastChecked = service.lastChecked
        updatesAutomatically = service.updatesAutomatically
    }

    /// Build the app's model from the main bundle and the environment.
    ///
    /// - Returns: The model with Sparkle where `UpdateFeed.isConfigured`,
    ///   the sample in a snapshot run, and no updater otherwise.
    private static func makeShared() -> UpdatesModel {
        let info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        let environment: [String: String] = ProcessInfo.processInfo.environment
        if environment["RIMU_SNAPSHOT_DIR"] != nil {
            return UpdatesModel(service: SampleUpdateService(), version: "1.0", build: "160")
        }
        let service: (any UpdateService)? =
            UpdateFeed.isConfigured(info: info, bundleURL: Bundle.main.bundleURL, environment: environment)
            ? SparkleUpdateService() : nil
        return UpdatesModel(
            service: service,
            version: info["CFBundleShortVersionString"] as? String,
            build: info["CFBundleVersion"] as? String)
    }
}

/// The updater of a snapshot run: checked today at 14:05, never checks.
@MainActor
final class SampleUpdateService: UpdateService {
    /// A check could be started.
    let canCheck: Bool = true
    /// Today at 14:05.
    let lastChecked: Date? = Calendar.current.date(bySettingHour: 14, minute: 5, second: 0, of: Date())
    /// On, as in the frame; a change is kept for the run.
    var updatesAutomatically: Bool = true
    /// Unused: nothing changes by itself.
    var onChange: (@MainActor () -> Void)?

    /// Does nothing.
    func check() {}
}
