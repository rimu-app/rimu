import AppKit
import Observation
import SwiftUI

/// The theme every `Palette` colour resolves from, app-wide.
///
/// How switching repaints every window at once: each `Palette` colour is a
/// computed property that reads `colors` here, an `@Observable` property, so
/// every SwiftUI body that uses a Palette colour (in any window: main,
/// Settings, compose, Zen, Activity, popovers) is recorded as depending on it
/// and is re-evaluated when `apply` swaps the table; views that use no
/// Palette colour are untouched and no view identity changes (no state
/// resets). Each colour is a dynamic `NSColor` holding the theme's light and
/// dark values, so a Mode change is still resolved by AppKit's appearance
/// alone. AppKit-drawn text (the compose editor) listens for
/// `didChangeNotification` and recolours itself.
@Observable
public final class ActiveTheme: @unchecked Sendable {
    /// The app's instance. Changed on the main thread only.
    public static let shared: ActiveTheme = ActiveTheme()

    /// Posted on the main thread after the theme changed.
    public static let didChangeNotification: Notification.Name = Notification.Name("RimuActiveThemeDidChange")

    /// The active theme.
    public private(set) var theme: Theme
    /// One dynamic colour per token for `theme`.
    private(set) var colors: [ThemeToken: Color]
    /// The same colours for AppKit.
    @ObservationIgnored private(set) var nsColors: [ThemeToken: NSColor]

    /// Start with the default theme.
    ///
    /// - Parameter theme: The first theme.
    init(theme: Theme = BuiltInThemes.standard) {
        self.theme = theme
        let table: [ThemeToken: NSColor] = Self.table(for: theme)
        self.nsColors = table
        self.colors = table.mapValues { Color(nsColor: $0) }
    }

    /// Make a theme the active one; does nothing when it already is.
    ///
    /// - Parameter newTheme: The theme.
    @MainActor
    public func apply(_ newTheme: Theme) {
        guard newTheme != theme else { return }
        let table: [ThemeToken: NSColor] = Self.table(for: newTheme)
        nsColors = table
        theme = newTheme
        colors = table.mapValues { Color(nsColor: $0) }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// A token's colour (observed: the reading view re-renders on a change).
    ///
    /// - Parameter token: The token.
    /// - Returns: The dynamic colour.
    func color(_ token: ThemeToken) -> Color {
        colors[token] ?? .clear
    }

    /// A token's colour for AppKit (not observed).
    ///
    /// - Parameter token: The token.
    /// - Returns: The dynamic colour.
    func nsColor(_ token: ThemeToken) -> NSColor {
        nsColors[token] ?? .clear
    }

    /// Dynamic colours for every token of a theme: the light set's value in
    /// the aqua appearance, the dark set's in dark aqua.
    ///
    /// - Parameter theme: The theme.
    /// - Returns: The table.
    static func table(for theme: Theme) -> [ThemeToken: NSColor] {
        var table: [ThemeToken: NSColor] = [:]
        for token in ThemeToken.allCases {
            let light: NSColor = nsColor(theme.light[token])
            let dark: NSColor = nsColor(theme.dark[token])
            table[token] = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            }
        }
        return table
    }

    /// An sRGB colour from a theme colour.
    ///
    /// - Parameter colour: The theme colour.
    /// - Returns: The colour, alpha included.
    static func nsColor(_ colour: ThemeColor) -> NSColor {
        NSColor(
            srgbRed: CGFloat(colour.red) / 255, green: CGFloat(colour.green) / 255, blue: CGFloat(colour.blue) / 255,
            alpha: CGFloat(colour.alpha) / 255)
    }

    /// A static colour of one set (theme card previews draw other themes).
    ///
    /// - Parameters:
    ///   - set: The set.
    ///   - token: The token.
    /// - Returns: The colour.
    static func color(in set: ColorSet, _ token: ThemeToken) -> Color {
        Color(nsColor: nsColor(set[token]))
    }
}
