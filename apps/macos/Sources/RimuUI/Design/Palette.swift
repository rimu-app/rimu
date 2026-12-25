import AppKit
import SwiftUI

/// Every colour the views draw with, by its Figma "Rimu color" token
/// (`PaletteColor.token` is the one table). Each resolves from the active
/// theme (`ActiveTheme`) for the current appearance, so switching theme or
/// Mode repaints at once.
public enum Palette {
    /// Fjord blue accent: selection bar, unread mark, links in snippets.
    public static var accent: Color { color(.accent) }
    /// The window background behind the list.
    public static var window: Color { color(.window) }
    /// The sidebar background.
    public static var sidebar: Color { color(.sidebar) }
    /// Raised surfaces: the reading pane.
    public static var surface: Color { color(.surface) }
    /// Inset fills: the search field, bars.
    public static var inset: Color { color(.inset) }
    /// The selected row background.
    public static var selected: Color { color(.selected) }
    /// Hairline dividers.
    public static var borderSubtle: Color { color(.borderSubtle) }
    /// Stronger outlines, used sparingly.
    public static var borderStrong: Color { color(.borderStrong) }
    /// border/control: the outline of a control (buttons, pop-up buttons,
    /// text fields) and the switch's off track, at 3:1 on the main surfaces.
    public static var borderControl: Color { color(.borderControl) }
    /// Main text.
    public static var textPrimary: Color { color(.textPrimary) }
    /// Secondary text: previews, metadata.
    public static var textSecondary: Color { color(.textSecondary) }
    /// Tertiary text: dates, counts, captions.
    public static var textTertiary: Color { color(.textTertiary) }
    /// Success (the "up to date" dot).
    public static var success: Color { color(.success) }
    /// Warnings (sync failures, the star).
    public static var warning: Color { color(.warning) }
    /// Aurora green, start of the aurora line.
    public static var auroraGreen: Color { color(.auroraGreen) }
    /// Aurora blue, middle of the aurora line.
    public static var auroraBlue: Color { color(.auroraBlue) }
    /// Aurora violet, end of the aurora line.
    public static var auroraViolet: Color { color(.auroraViolet) }
    /// bg/elevated: popovers and floating bars.
    public static var elevated: Color { color(.elevated) }
    /// bg/hover: rows under the pointer.
    public static var hover: Color { color(.hover) }
    /// bg/selected-accent: accent-tinted selection.
    public static var selectedAccent: Color { color(.selectedAccent) }
    /// text/accent: accent-coloured text.
    public static var textAccent: Color { color(.textAccent) }
    /// accent/soft: faint accent fills.
    public static var accentSoft: Color { color(.accentSoft) }
    /// highlight/match: matched words in search snippets.
    public static var highlightMatch: Color { color(.highlightMatch) }
    /// status/danger: errors.
    public static var danger: Color { color(.danger) }
    /// status/danger-soft: the fill of danger banners.
    public static var dangerSoft: Color { color(.dangerSoft) }
    /// status/warning-soft: the Outbox's offline strip.
    public static var warningSoft: Color { color(.warningSoft) }
    /// accent/button: the fill of a primary button (accent/default unless that
    /// is too light for its text/on-accent label).
    public static var accentButton: Color { color(.accentButton) }
    /// text/on-accent: text and icons on accent fills (dark in Catppuccin Mocha).
    public static var textOnAccent: Color { color(.textOnAccent) }
    /// bg/overlay: the scrim behind the command palette (translucent).
    public static var overlay: Color { color(.overlay) }
    /// icon/facet: the tinted facet of icons.
    public static var iconFacet: Color { color(.iconFacet) }
    /// avatar/blue-bg: the fill of a blue initials avatar.
    public static var avatarBlueBackground: Color { color(.avatarBlueBackground) }
    /// avatar/blue-fg: the initials on a blue avatar.
    public static var avatarBlueForeground: Color { color(.avatarBlueForeground) }
    /// avatar/teal-bg.
    public static var avatarTealBackground: Color { color(.avatarTealBackground) }
    /// avatar/teal-fg.
    public static var avatarTealForeground: Color { color(.avatarTealForeground) }
    /// avatar/green-bg.
    public static var avatarGreenBackground: Color { color(.avatarGreenBackground) }
    /// avatar/green-fg.
    public static var avatarGreenForeground: Color { color(.avatarGreenForeground) }
    /// avatar/amber-bg.
    public static var avatarAmberBackground: Color { color(.avatarAmberBackground) }
    /// avatar/amber-fg.
    public static var avatarAmberForeground: Color { color(.avatarAmberForeground) }
    /// avatar/coral-bg.
    public static var avatarCoralBackground: Color { color(.avatarCoralBackground) }
    /// avatar/coral-fg.
    public static var avatarCoralForeground: Color { color(.avatarCoralForeground) }
    /// avatar/pink-bg.
    public static var avatarPinkBackground: Color { color(.avatarPinkBackground) }
    /// avatar/pink-fg.
    public static var avatarPinkForeground: Color { color(.avatarPinkForeground) }
    /// avatar/violet-bg.
    public static var avatarVioletBackground: Color { color(.avatarVioletBackground) }
    /// avatar/violet-fg.
    public static var avatarVioletForeground: Color { color(.avatarVioletForeground) }
    /// avatar/slate-bg.
    public static var avatarSlateBackground: Color { color(.avatarSlateBackground) }
    /// avatar/slate-fg.
    public static var avatarSlateForeground: Color { color(.avatarSlateForeground) }
    /// marker/blue: a blue account shape.
    public static var markerBlue: Color { color(.markerBlue) }
    /// marker/green: the same in green.
    public static var markerGreen: Color { color(.markerGreen) }
    /// marker/amber: the same in amber.
    public static var markerAmber: Color { color(.markerAmber) }
    /// marker/coral: the same in coral.
    public static var markerCoral: Color { color(.markerCoral) }
    /// marker/pink: the same in pink.
    public static var markerPink: Color { color(.markerPink) }
    /// marker/violet: the same in violet.
    public static var markerViolet: Color { color(.markerViolet) }
    /// account/personal, account/work, account/oss: the account dots, cycled in account order.
    public static var accountColors: [Color] {
        [color(.accountPersonal), color(.accountWork), color(.accountOSS)]
    }

    /// The dot colour of the account at a position, cycling through `accountColors`.
    ///
    /// - Parameter index: The account's position in the sidebar.
    /// - Returns: The colour.
    public static func accountColor(at index: Int) -> Color {
        let colors: [Color] = accountColors
        return colors[((index % colors.count) + colors.count) % colors.count]
    }

    /// The faint text of a row (dates, counts, previews): text/tertiary, or
    /// text/secondary while the row sits on a selection or highlight fill
    /// (bg/selected, bg/selected-accent), where text/tertiary is too faint.
    ///
    /// - Parameter isSelected: Whether the row is drawn on a selection or highlight fill.
    /// - Returns: The colour.
    public static func faintText(isSelected: Bool) -> Color {
        // Already resolved for Increase Contrast: drawn as is, not remapped again.
        ActiveTheme.shared.color(
            faintTextColor(isSelected: isSelected, increasedContrast: DisplayContrast.shared.isIncreased).token)
    }

    /// The Palette colour `faintText(isSelected:)` draws with.
    ///
    /// - Parameters:
    ///   - isSelected: Whether the row is drawn on a selection or highlight fill.
    ///   - increasedContrast: Whether Increase Contrast is on: faint text then
    ///     takes the medium colour on every row (Figma "With Increase Contrast on").
    /// - Returns: `.textSecondary` when selected or with Increase Contrast, else `.textTertiary`.
    static func faintTextColor(isSelected: Bool, increasedContrast: Bool = false) -> PaletteColor {
        isSelected || increasedContrast ? .textSecondary : .textTertiary
    }

    /// A Palette colour from the active theme (observed by SwiftUI), after
    /// the Increase Contrast remap (`DisplayContrast.resolved`).
    ///
    /// - Parameter paletteColor: The colour.
    /// - Returns: The dynamic colour of its token.
    static func color(_ paletteColor: PaletteColor) -> Color {
        ActiveTheme.shared.color(
            DisplayContrast.resolved(paletteColor, increased: DisplayContrast.shared.isIncreased).token)
    }

    /// A Palette colour for AppKit drawing, after the Increase Contrast
    /// remap; re-read it after `ActiveTheme.didChangeNotification`.
    ///
    /// - Parameter paletteColor: The colour.
    /// - Returns: The dynamic colour of its token.
    static func nsColor(_ paletteColor: PaletteColor) -> NSColor {
        ActiveTheme.shared.nsColor(
            DisplayContrast.resolved(paletteColor, increased: DisplayContrast.shared.isIncreased).token)
    }
}

/// The Palette's colours, one per `ThemeToken`.
public enum PaletteColor: CaseIterable, Sendable {
    case accent, window, sidebar, surface, inset, selected, borderSubtle, borderStrong
    case textPrimary, textSecondary, textTertiary, success, warning
    case auroraGreen, auroraBlue, auroraViolet
    case elevated, hover, selectedAccent, textAccent, accentSoft, highlightMatch
    case danger, dangerSoft, warningSoft, textOnAccent, overlay, iconFacet
    case avatarBlueBackground, avatarBlueForeground, avatarTealBackground, avatarTealForeground
    case avatarGreenBackground, avatarGreenForeground, avatarAmberBackground, avatarAmberForeground
    case avatarCoralBackground, avatarCoralForeground, avatarPinkBackground, avatarPinkForeground
    case avatarVioletBackground, avatarVioletForeground, avatarSlateBackground, avatarSlateForeground
    case markerBlue, markerGreen, markerAmber, markerCoral, markerPink, markerViolet
    case accountPersonal, accountWork, accountOSS
    case toggleKnobOn
    case borderControl, accentButton

    /// The Figma token each Palette colour is drawn with: the one mapping table.
    public var token: ThemeToken {
        switch self {
        case .accent: return .accentDefault
        case .window: return .bgWindow
        case .sidebar: return .bgSidebar
        case .surface: return .bgSurface
        case .inset: return .bgInset
        case .selected: return .bgSelected
        case .borderSubtle: return .borderSubtle
        case .borderStrong: return .borderStrong
        case .textPrimary: return .textPrimary
        case .textSecondary: return .textSecondary
        case .textTertiary: return .textTertiary
        case .success: return .statusSuccess
        case .warning: return .statusWarning
        case .auroraGreen: return .auroraGreen
        case .auroraBlue: return .auroraBlue
        case .auroraViolet: return .auroraViolet
        case .elevated: return .bgElevated
        case .hover: return .bgHover
        case .selectedAccent: return .bgSelectedAccent
        case .textAccent: return .textAccent
        case .accentSoft: return .accentSoft
        case .highlightMatch: return .highlightMatch
        case .danger: return .statusDanger
        case .dangerSoft: return .statusDangerSoft
        case .warningSoft: return .statusWarningSoft
        case .textOnAccent: return .textOnAccent
        case .overlay: return .bgOverlay
        case .iconFacet: return .iconFacet
        case .avatarBlueBackground: return .avatarBlueBg
        case .avatarBlueForeground: return .avatarBlueFg
        case .avatarTealBackground: return .avatarTealBg
        case .avatarTealForeground: return .avatarTealFg
        case .avatarGreenBackground: return .avatarGreenBg
        case .avatarGreenForeground: return .avatarGreenFg
        case .avatarAmberBackground: return .avatarAmberBg
        case .avatarAmberForeground: return .avatarAmberFg
        case .avatarCoralBackground: return .avatarCoralBg
        case .avatarCoralForeground: return .avatarCoralFg
        case .avatarPinkBackground: return .avatarPinkBg
        case .avatarPinkForeground: return .avatarPinkFg
        case .avatarVioletBackground: return .avatarVioletBg
        case .avatarVioletForeground: return .avatarVioletFg
        case .avatarSlateBackground: return .avatarSlateBg
        case .avatarSlateForeground: return .avatarSlateFg
        case .markerBlue: return .markerBlue
        case .markerGreen: return .markerGreen
        case .markerAmber: return .markerAmber
        case .markerCoral: return .markerCoral
        case .markerPink: return .markerPink
        case .markerViolet: return .markerViolet
        case .accountPersonal: return .accountPersonal
        case .accountWork: return .accountWork
        case .accountOSS: return .accountOss
        case .toggleKnobOn: return .toggleKnobOn
        case .borderControl: return .borderControl
        case .accentButton: return .accentButton
        }
    }
}
