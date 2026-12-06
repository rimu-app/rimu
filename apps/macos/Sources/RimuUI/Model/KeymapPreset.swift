import Foundation
import Observation

/// A set of keyboard shortcuts the user can choose in Settings › Shortcuts.
public enum KeymapPreset: String, CaseIterable, Equatable, Sendable {
    /// Single keys as in Gmail (`j`, `k`, `e`, `r`): the default.
    case gmail
    /// The keys of Apple Mail on the Mac (`⌘R`, `⇧⌘D`, `⌃⌘A`).
    case appleMail
    /// The keys of Outlook for Mac (`⌘R`, `⌘J`, `⌃E`).
    case outlook

    /// The preset's name in the Settings control.
    public var title: String {
        switch self {
        case .gmail: return "Gmail"
        case .appleMail: return "Apple Mail"
        case .outlook: return "Outlook"
        }
    }
}

/// The chosen shortcut preset, kept in the preference store.
@MainActor
@Observable
public final class KeymapSettings {
    /// The preset in use. Applies at once to keys, menus and key caps.
    public var preset: KeymapPreset {
        didSet { store.set(preset.rawValue, forKey: Keys.preset) }
    }

    /// Where the preference lives.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference key of the preset's raw value, for `@AppStorage`.
    public nonisolated static let presetKey: String = "shortcuts.preset"

    /// The preference keys.
    enum Keys {
        /// The preset's raw value.
        static let preset: String = KeymapSettings.presetKey
    }

    /// Read the preference (Gmail when unset or when the stored name is unknown).
    ///
    /// - Parameter store: Where it lives.
    public init(store: PreferenceStore) {
        self.store = store
        self.preset = (store.object(forKey: Keys.preset) as? String).flatMap(KeymapPreset.init(rawValue:)) ?? .gmail
    }
}
