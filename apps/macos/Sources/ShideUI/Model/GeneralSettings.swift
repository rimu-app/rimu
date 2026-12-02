import Foundation
import Observation

/// General preferences kept in the preference store. Shown in Settings ›
/// General ("Show mail in Spotlight").
@MainActor
@Observable
public final class GeneralSettings {
    /// Whether mail is listed in Spotlight. On by default.
    public var showsMailInSpotlight: Bool {
        didSet { store.set(showsMailInSpotlight, forKey: Keys.showsMailInSpotlight) }
    }

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// Whether mail is listed in Spotlight.
        static let showsMailInSpotlight: String = "general.showsMailInSpotlight"
    }

    /// Read the preferences (mail in Spotlight on when unset).
    ///
    /// - Parameter store: Where they live.
    public init(store: PreferenceStore) {
        self.store = store
        self.showsMailInSpotlight = store.object(forKey: Keys.showsMailInSpotlight) as? Bool ?? true
    }
}
