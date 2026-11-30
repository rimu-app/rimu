import AppKit
import Foundation
import Observation

/// The app's theme.
public enum Theme: String, CaseIterable, Sendable {
    /// Follow the system.
    case system
    /// Always light.
    case light
    /// Always dark.
    case dark

    /// The segment label.
    public var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// The AppKit appearance, or `nil` to follow the system.
    public var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light: return .aqua
        case .dark: return .darkAqua
        }
    }
}

/// Appearance preferences, kept in the preference store: the theme and the
/// message list options (snippets, day groups, sender avatars). All apply live.
@MainActor
@Observable
public final class AppearanceSettings {
    /// The theme.
    public var theme: Theme {
        didSet { store.set(theme.rawValue, forKey: Keys.theme) }
    }
    /// Whether message rows show their snippet line.
    public var showsSnippets: Bool {
        didSet { store.set(showsSnippets, forKey: Keys.showsSnippets) }
    }
    /// Whether the message list is grouped under day headers.
    public var groupsByDay: Bool {
        didSet { store.set(groupsByDay, forKey: Keys.groupsByDay) }
    }
    /// Whether senders get avatars: initials on a colour picked from the
    /// address, or the company's logo (looked up from the sender's domain).
    /// Off, the list has no avatars, the reading pane keeps its plain ones
    /// and no logo is looked up.
    public var showsSenderAvatars: Bool {
        didSet { store.set(showsSenderAvatars, forKey: Keys.showsSenderAvatars) }
    }

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// The theme's raw value.
        static let theme: String = "appearance.theme"
        /// Whether snippets show.
        static let showsSnippets: String = "appearance.showsSnippets"
        /// Whether the list is grouped by day.
        static let groupsByDay: String = "appearance.groupsByDay"
        /// Whether sender avatars show.
        static let showsSenderAvatars: String = "appearance.senderAvatars"
    }

    /// Read the preferences (System, snippets on, grouped by day, sender
    /// avatars on when unset).
    ///
    /// - Parameter store: Where they live.
    public init(store: PreferenceStore) {
        self.store = store
        self.theme = (store.object(forKey: Keys.theme) as? String).flatMap(Theme.init(rawValue:)) ?? .system
        self.showsSnippets = store.object(forKey: Keys.showsSnippets) as? Bool ?? true
        self.groupsByDay = store.object(forKey: Keys.groupsByDay) as? Bool ?? true
        self.showsSenderAvatars = store.object(forKey: Keys.showsSenderAvatars) as? Bool ?? true
    }

    /// Apply the theme to the whole app.
    public func applyTheme() {
        NSApp.appearance = theme.appearanceName.flatMap(NSAppearance.init(named:))
    }
}
