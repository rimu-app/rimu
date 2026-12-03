import Foundation

/// A complete set of theme colours: one value for every `ThemeToken`, and
/// which appearance the colours were made for (a theme file's `light` or
/// `dark` section).
public struct ColorSet: Equatable, Sendable {
    /// The appearance these colours were made for. A theme file with one
    /// section uses that section for both modes, so its light-mode set can be
    /// a dark one.
    public let scheme: ReadingAppearance
    /// Every token's colour.
    public let colors: [ThemeToken: ThemeColor]

    /// Create a set, taking any token `colors` lacks from `fallback`.
    ///
    /// - Parameters:
    ///   - scheme: The appearance the colours were made for.
    ///   - colors: The colours given.
    ///   - fallback: Where a missing token's colour comes from (Arctic's set
    ///     of the same mode); `nil` for a table that must already be complete.
    public init(scheme: ReadingAppearance, colors: [ThemeToken: ThemeColor], fallback: ColorSet? = nil) {
        var complete: [ThemeToken: ThemeColor] = fallback?.colors ?? [:]
        complete.merge(colors) { _, given in given }
        precondition(ThemeToken.allCases.allSatisfy { complete[$0] != nil }, "a colour set needs every token")
        self.scheme = scheme
        self.colors = complete
    }

    /// The colour of a token.
    ///
    /// - Parameter token: The token.
    /// - Returns: Its colour (every set has every token).
    public subscript(token: ThemeToken) -> ThemeColor {
        colors[token] ?? ThemeColor(rgba: 0x000000FF)
    }
}

/// Where a theme comes from.
public enum ThemeOrigin: Equatable, Sendable {
    /// Shipped with the app.
    case builtIn
    /// Imported from a theme file, kept in `<data>/themes/<fileName>`.
    case imported(fileName: String)
}

/// A named pair of colour sets, light and dark. The Appearance "Mode"
/// control picks which one is used.
public struct Theme: Equatable, Sendable, Identifiable {
    /// The name shown in the picker; unique among the themes.
    public let name: String
    /// The author a theme file names, if any.
    public let author: String?
    /// The colours in the light mode.
    public let light: ColorSet
    /// The colours in the dark mode.
    public let dark: ColorSet
    /// Built in or imported.
    public let origin: ThemeOrigin

    /// The theme's identity: its name.
    public var id: String { name }

    /// Create a theme.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - author: The author, if any.
    ///   - light: The light-mode colours.
    ///   - dark: The dark-mode colours.
    ///   - origin: Built in or imported.
    public init(name: String, author: String? = nil, light: ColorSet, dark: ColorSet, origin: ThemeOrigin) {
        self.name = name
        self.author = author
        self.light = light
        self.dark = dark
        self.origin = origin
    }

    /// Whether the theme has a single set used for both modes (a file with
    /// only `light` or only `dark`).
    public var hasSingleSet: Bool {
        light.scheme == dark.scheme
    }

    /// The set used in an appearance.
    ///
    /// - Parameter appearance: The window's appearance (light or dark aqua).
    /// - Returns: `light` or `dark`.
    public func set(for appearance: ReadingAppearance) -> ColorSet {
        switch appearance {
        case .light:
            return light
        case .dark:
            return dark
        }
    }

    /// The same theme under another name (a clash with a built-in name).
    ///
    /// - Parameter newName: The name.
    /// - Returns: The renamed theme.
    public func renamed(_ newName: String) -> Theme {
        Theme(name: newName, author: author, light: light, dark: dark, origin: origin)
    }

    /// The same theme with another origin.
    ///
    /// - Parameter newOrigin: The origin.
    /// - Returns: The theme.
    public func with(origin newOrigin: ThemeOrigin) -> Theme {
        Theme(name: name, author: author, light: light, dark: dark, origin: newOrigin)
    }
}

/// Which colour set and which window appearance follow from the Mode control
/// and the theme.
public enum ThemeResolution {
    /// The appearance the app is forced to, or `nil` to follow the system.
    /// The Mode decides, except for a single-set theme: its one set decides,
    /// so the window chrome, `prefers-color-scheme` in mail and the paper card
    /// always agree with the colours on screen.
    ///
    /// - Parameters:
    ///   - mode: The Mode control's value.
    ///   - theme: The active theme.
    /// - Returns: The forced appearance, or `nil`.
    public static func forcedAppearance(mode: AppearanceMode, theme: Theme) -> ReadingAppearance? {
        if theme.hasSingleSet {
            return theme.light.scheme
        }
        switch mode {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    /// The active colour set.
    ///
    /// - Parameters:
    ///   - mode: The Mode control's value.
    ///   - theme: The active theme.
    ///   - systemAppearance: The system's appearance (used by System).
    /// - Returns: The set the app draws with.
    public static func activeSet(mode: AppearanceMode, theme: Theme, systemAppearance: ReadingAppearance) -> ColorSet {
        theme.set(for: forcedAppearance(mode: mode, theme: theme) ?? systemAppearance)
    }
}
