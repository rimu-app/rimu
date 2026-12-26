import AppKit
import Foundation
import Observation

/// The Appearance "Mode" control: which of the theme's two colour sets is used.
public enum AppearanceMode: String, CaseIterable, Sendable {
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

extension ReadingAppearance {
    /// The AppKit appearance name: aqua or dark aqua.
    public var appearanceName: NSAppearance.Name {
        switch self {
        case .light: return .aqua
        case .dark: return .darkAqua
        }
    }
}

/// Appearance preferences, kept in the preference store: the Mode, the
/// text size, the titles under icons, the message list options (snippets, day groups, sender avatars) and whether
/// light emails are darkened. All apply live.
/// The colour theme itself is `ThemeLibrary`.
@MainActor
@Observable
public final class AppearanceSettings {
    /// The Mode (System, Light, Dark).
    public var mode: AppearanceMode {
        didSet { store.set(mode.rawValue, forKey: Keys.mode) }
    }
    /// The text size of the app's own text (not email bodies).
    public var textSize: TextSize {
        didSet {
            guard persistsTextSize else { return }
            store.set(textSize.rawValue, forKey: Keys.textSize)
        }
    }
    /// Whether `textSize` changes are written to the store (`false` in a
    /// snapshot run that sets the size in memory).
    @ObservationIgnored public var persistsTextSize: Bool = true
    /// Whether the toolbar's and the message's icon buttons have titles
    /// under them, in a window wide enough for them.
    public var showsIconTitles: Bool {
        didSet { store.set(showsIconTitles, forKey: Keys.showsIconTitles) }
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
    /// address, or the company's logo while `showsCompanyLogos` is on.
    /// Off, the list has no avatars, the reading pane keeps its plain ones
    /// and no logo is looked up.
    public var showsSenderAvatars: Bool {
        didSet {
            store.set(showsSenderAvatars, forKey: Keys.showsSenderAvatars)
            // Stored with it: without a stored choice, avatars being off means that logos are off too (`init`).
            store.set(showsCompanyLogos, forKey: Keys.showsCompanyLogos)
        }
    }
    /// Whether avatars show the company's logo, which is looked up from the
    /// sender's domain. Off, avatars show initials and nothing is looked up.
    public var showsCompanyLogos: Bool {
        didSet { store.set(showsCompanyLogos, forKey: Keys.showsCompanyLogos) }
    }
    /// Whether logos are shown and looked up at all: only on an avatar.
    public var usesCompanyLogos: Bool {
        showsSenderAvatars && showsCompanyLogos
    }

    /// Whether HTML mail made for a white page is darkened while the colour
    /// set is a dark one ("Darken light emails"). Off, such mail is shown as
    /// it was written on the light paper card (see `BodyPaper`).
    public var darkensLightEmails: Bool {
        didSet { store.set(darkensLightEmails, forKey: Keys.darkensLightEmails) }
    }

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// The Mode's raw value (the key predates themes, when the Mode was called Theme).
        static let mode: String = "appearance.theme"
        /// The text size's raw value.
        static let textSize: String = "appearance.textSize"
        /// Whether titles show under icons.
        static let showsIconTitles: String = "appearance.showsIconTitles"
        /// Whether snippets show.
        static let showsSnippets: String = "appearance.showsSnippets"
        /// Whether the list is grouped by day.
        static let groupsByDay: String = "appearance.groupsByDay"
        /// Whether sender avatars show.
        static let showsSenderAvatars: String = "appearance.senderAvatars"
        /// Whether avatars show company logos.
        static let showsCompanyLogos: String = "appearance.companyLogos"
        /// Whether light emails are darkened.
        static let darkensLightEmails: String = "appearance.darkensLightEmails"
    }

    /// Read the preferences (System, Default text size, titles under icons, snippets on, grouped by day, sender
    /// avatars on, light emails darkened when unset). Company logos are on
    /// when unset, but off for someone who turned sender avatars off when
    /// that switch was also the one for logos.
    ///
    /// - Parameter store: Where they live.
    public init(store: PreferenceStore) {
        self.store = store
        self.mode = (store.object(forKey: Keys.mode) as? String).flatMap(AppearanceMode.init(rawValue:)) ?? .system
        self.textSize = (store.object(forKey: Keys.textSize) as? String).flatMap(TextSize.init(rawValue:)) ?? .default
        self.showsIconTitles = store.object(forKey: Keys.showsIconTitles) as? Bool ?? true
        self.showsSnippets = store.object(forKey: Keys.showsSnippets) as? Bool ?? true
        self.groupsByDay = store.object(forKey: Keys.groupsByDay) as? Bool ?? true
        let showsAvatars: Bool = store.object(forKey: Keys.showsSenderAvatars) as? Bool ?? true
        self.showsSenderAvatars = showsAvatars
        self.showsCompanyLogos = store.object(forKey: Keys.showsCompanyLogos) as? Bool ?? showsAvatars
        self.darkensLightEmails = store.object(forKey: Keys.darkensLightEmails) as? Bool ?? true
    }

    /// Apply the Mode, the text size and a colour theme to the whole app: the
    /// theme becomes the one every Palette colour resolves from, the text
    /// size the one every `Typography` font does, and the app's appearance
    /// follows the Mode (a single-set theme forces its set's appearance; see
    /// `ThemeResolution`).
    ///
    /// - Parameters:
    ///   - theme: The active theme.
    ///   - forcesAppearance: Whether to set the app's appearance (`false` when
    ///     a snapshot run forces one).
    public func apply(theme: Theme, forcesAppearance: Bool = true) {
        ActiveTheme.shared.apply(theme)
        TextScale.shared.apply(textSize)
        guard forcesAppearance else { return }
        let forced: ReadingAppearance? = ThemeResolution.forcedAppearance(mode: mode, theme: theme)
        NSApp?.appearance = forced.flatMap { NSAppearance(named: $0.appearanceName) }
    }
}
