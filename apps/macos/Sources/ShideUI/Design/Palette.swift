import AppKit
import SwiftUI

/// Shide's arctic colours, each with a light (snow) and dark (polar night) variant.
///
/// Values follow the "Shide color" variables in the Figma file.
public enum Palette {
    /// Fjord blue accent: selection bar, unread mark, links in snippets.
    public static let accent: Color = dynamic(light: 0x1F7AA3, dark: 0x3C97C2)
    /// The window background behind the list.
    public static let window: Color = dynamic(light: 0xF3F6F9, dark: 0x121922)
    /// The sidebar background.
    public static let sidebar: Color = dynamic(light: 0xE7EDF2, dark: 0x0D131A)
    /// Raised surfaces: the reading pane.
    public static let surface: Color = dynamic(light: 0xFBFCFD, dark: 0x161E28)
    /// Inset fills: the search field, bars.
    public static let inset: Color = dynamic(light: 0xE4EBF1, dark: 0x1C2631)
    /// The selected row background.
    public static let selected: Color = dynamic(light: 0xD9E5EE, dark: 0x22303F)
    /// Hairline dividers.
    public static let borderSubtle: Color = dynamic(light: 0xDAE3EA, dark: 0x212C38)
    /// Stronger outlines, used sparingly.
    public static let borderStrong: Color = dynamic(light: 0xBFCCD8, dark: 0x34424F)
    /// Main text.
    public static let textPrimary: Color = dynamic(light: 0x15212C, dark: 0xE6EDF3)
    /// Secondary text: previews, metadata.
    public static let textSecondary: Color = dynamic(light: 0x4D6071, dark: 0x9DAFBF)
    /// Tertiary text: dates, counts, captions.
    public static let textTertiary: Color = dynamic(light: 0x8294A3, dark: 0x627587)
    /// Success (the "up to date" dot).
    public static let success: Color = dynamic(light: 0x2B8A6C, dark: 0x5FC6A3)
    /// Warnings (sync failures, the star).
    public static let warning: Color = dynamic(light: 0x9C6C14, dark: 0xE3B462)
    /// Aurora green, start of the aurora line.
    public static let auroraGreen: Color = dynamic(light: 0x3DBF9A, dark: 0x62D9B4)
    /// Aurora blue, middle of the aurora line.
    public static let auroraBlue: Color = dynamic(light: 0x3B9BD1, dark: 0x5BB6E6)
    /// Aurora violet, end of the aurora line.
    public static let auroraViolet: Color = dynamic(light: 0x8B7BD8, dark: 0xA99BEA)
    /// bg/elevated: popovers and floating bars.
    public static let elevated: Color = dynamic(light: 0xFFFFFF, dark: 0x1E2834)
    /// bg/hover: rows under the pointer.
    public static let hover: Color = dynamic(light: 0xEAF0F5, dark: 0x1A232E)
    /// bg/selected-accent: accent-tinted selection.
    public static let selectedAccent: Color = dynamic(light: 0xD3E6F1, dark: 0x1B3848)
    /// text/accent: accent-coloured text.
    public static let textAccent: Color = dynamic(light: 0x1B6A8F, dark: 0x7FCBEA)
    /// accent/soft: faint accent fills.
    public static let accentSoft: Color = dynamic(light: 0xD5E8F2, dark: 0x1B3848)
    /// highlight/match: matched words in search snippets.
    public static let highlightMatch: Color = dynamic(light: 0xC5ECDD, dark: 0x1E4A42)
    /// status/danger: errors.
    public static let danger: Color = dynamic(light: 0xB8485A, dark: 0xE48390)
    /// status/danger-soft: the fill of danger banners.
    public static let dangerSoft: Color = dynamic(light: 0xF6E2E6, dark: 0x3C232A)
    /// status/warning-soft: the Outbox's offline strip.
    public static let warningSoft: Color = dynamic(light: 0xF5EEDD, dark: 0x353022)
    /// text/on-accent: text on accent fills (white in both modes).
    public static let textOnAccent: Color = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF)
    /// bg/overlay: the scrim behind the command palette (translucent).
    public static let overlay: Color = Color(
        nsColor: NSColor(name: nil) { appearance in
            let isDark: Bool = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? rgb(0x000000).withAlphaComponent(0.55) : rgb(0x0F1B26).withAlphaComponent(0.28)
        }
    )
    /// icon/facet: the tinted facet of icons.
    public static let iconFacet: Color = dynamic(light: 0xBBDAE9, dark: 0x24485D)
    /// account/personal, account/work, account/oss: the account dots, cycled in account order.
    public static let accountColors: [Color] = [
        dynamic(light: 0x4A7BD0, dark: 0x86A8E8),
        dynamic(light: 0x35967F, dark: 0x6CC7AC),
        dynamic(light: 0x8A68C0, dark: 0xB9A0E4),
    ]

    /// The dot colour of the account at a position, cycling through `accountColors`.
    ///
    /// - Parameter index: The account's position in the sidebar.
    /// - Returns: The colour.
    public static func accountColor(at index: Int) -> Color {
        accountColors[((index % accountColors.count) + accountColors.count) % accountColors.count]
    }

    /// A colour that follows the system appearance.
    ///
    /// - Parameters:
    ///   - light: 0xRRGGBB for light mode.
    ///   - dark: 0xRRGGBB for dark mode.
    /// - Returns: The dynamic colour.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark: Bool = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return rgb(isDark ? dark : light)
            }
        )
    }

    /// An sRGB colour from a hex value.
    ///
    /// - Parameter hex: 0xRRGGBB.
    /// - Returns: The colour.
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
