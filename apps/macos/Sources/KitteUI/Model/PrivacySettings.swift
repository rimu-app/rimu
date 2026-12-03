import Foundation
import Observation

/// Privacy preferences kept in the preference store. Shown in Settings ›
/// Remote content ("Update the tracker list automatically").
@MainActor
@Observable
public final class PrivacySettings {
    /// Whether the known-tracker list is checked for updates (at launch and
    /// daily; the core checks at most once a day). On by default.
    public var updatesTrackerListAutomatically: Bool {
        didSet { store.set(updatesTrackerListAutomatically, forKey: Keys.updatesTrackerList) }
    }

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// Whether the tracker list updates automatically.
        static let updatesTrackerList: String = "privacy.updatesTrackerList"
    }

    /// Read the preferences (automatic tracker list updates on when unset).
    ///
    /// - Parameter store: Where they live.
    public init(store: PreferenceStore) {
        self.store = store
        self.updatesTrackerListAutomatically = store.object(forKey: Keys.updatesTrackerList) as? Bool ?? true
    }
}
