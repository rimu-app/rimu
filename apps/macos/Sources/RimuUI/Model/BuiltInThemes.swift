import Foundation

/// The themes shipped with the app, in picker order. Their colours are the
/// Figma "Rimu color" modes (`BuiltInThemeData`, generated).
public enum BuiltInThemes {
    /// Arctic (Figma modes Arctic Light / Arctic Dark): where a theme file's
    /// missing tokens come from, and the colours of paper.
    public static let arctic: Theme = make("Arctic", BuiltInThemeData.arcticLight, BuiltInThemeData.arcticDark)
    /// Rimu (Rimu Light / Rimu Dark): the greens of the app icon.
    public static let rimu: Theme = make("Rimu", BuiltInThemeData.rimuLight, BuiltInThemeData.rimuDark)
    /// Solarized (Solarized Light / Solarized Dark).
    public static let solarized: Theme = make(
        "Solarized", BuiltInThemeData.solarizedLight, BuiltInThemeData.solarizedDark)
    /// Catppuccin (Catppuccin Latte / Catppuccin Mocha).
    public static let catppuccin: Theme = make(
        "Catppuccin", BuiltInThemeData.catppuccinLight, BuiltInThemeData.catppuccinDark)
    /// Monokai (Monokai Light / Monokai Dark).
    public static let monokai: Theme = make("Monokai", BuiltInThemeData.monokaiLight, BuiltInThemeData.monokaiDark)
    /// Mono (Mono Light / Mono Dark): greys only, with status colours kept. Its
    /// colours are not Figma modes (`scripts/themes/theme-tokens-local.json`).
    public static let mono: Theme = make("Mono", BuiltInThemeData.monoLight, BuiltInThemeData.monoDark)

    /// The default: the theme until one is chosen, and when the chosen one is gone.
    public static let standard: Theme = mono

    /// Every built-in theme, in picker order.
    public static let all: [Theme] = [arctic, rimu, solarized, catppuccin, monokai, mono]

    /// The built-in theme with a name, ignoring case.
    ///
    /// - Parameter name: The name.
    /// - Returns: The theme, or `nil`.
    public static func named(_ name: String) -> Theme? {
        all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Build a built-in theme from its generated tables.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - light: The light set's colours.
    ///   - dark: The dark set's colours.
    /// - Returns: The theme.
    private static func make(_ name: String, _ light: [ThemeToken: ThemeColor], _ dark: [ThemeToken: ThemeColor]) -> Theme {
        Theme(
            name: name, light: ColorSet(scheme: .light, colors: light), dark: ColorSet(scheme: .dark, colors: dark),
            origin: .builtIn)
    }
}
