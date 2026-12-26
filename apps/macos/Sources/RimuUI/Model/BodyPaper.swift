import CoreGraphics
import Foundation

/// The appearance the reading pane is drawn in.
public enum ReadingAppearance: Sendable, CaseIterable {
    /// The light appearance (aqua).
    case light
    /// The dark appearance (dark aqua).
    case dark
}

/// How a message body is shown, decided by `BodyPaper.treatment`.
public enum BodyTreatment: Equatable, Hashable, Sendable, CaseIterable {
    /// Straight on the pane, as the mail (or the theme) colours it.
    case asIs
    /// Straight on the pane, with the mail's light colours remapped to dark
    /// ones by `DarkenScript` after it loads.
    case darkened
    /// On the light paper card (`BodyPaperCard`), rendered with the light
    /// colour scheme.
    case paper
}

/// How light-only HTML mail is shown while the active colour set is a dark
/// one, and the measurements of the light "paper" card.
///
/// HTML mail that declares no dark support (the core's `needsLightPaper`) is
/// darkened in a dark set: `DarkenScript` remaps its colours and it sits
/// straight on the pane. With darkening off it is shown as it was written on
/// the paper card instead (Figma "Reading view, HTML mail on paper — Dark",
/// node "HTML paper"): a white card, rendered with the light colour scheme
/// and dimmed to 90% brightness. With themes, either applies whenever the
/// active colour set is a dark one (the theme's dark set, or the one set of a
/// dark-only theme file). A light set, plain text, Markdown-authored mail and
/// HTML that declares dark support are drawn straight on the pane, unchanged.
///
/// `treatment` is the one place that decides this. Its `darkening` argument
/// is `darkening(setting:showsOriginal:)`: the Appearance setting "Darken
/// light emails" and, in the reading view, the message's own "Show Original"
/// choice (`OriginalChoices`, offered where `offersOriginal` says so).
public enum BodyPaper {
    /// The card's corner radius.
    public static let cornerRadius: CGFloat = 8
    /// The card's inner padding above and below the body.
    public static let verticalPadding: CGFloat = 20
    /// The card's inner padding at the sides of the body.
    public static let horizontalPadding: CGFloat = 24
    /// The black overlay's opacity that dims the card and its content to
    /// 90% brightness (white reads as #E6E6E6, the Figma fill).
    public static let dimming: Double = 0.1
    /// The per-message button's title while the body is darkened.
    public static let showOriginalTitle: String = "Show Original"
    /// The per-message button's title while the original is shown.
    public static let showDarkenedTitle: String = "Show Darkened"

    /// Whether a message's light-only body is darkened rather than put on
    /// the paper card: the setting (Settings › Appearance › "Darken light
    /// emails") is on and the user has not asked for this message's original.
    ///
    /// - Parameters:
    ///   - setting: `AppearanceSettings.darkensLightEmails`.
    ///   - showsOriginal: The message's own choice (`OriginalChoices`); `false`
    ///     where there is none (the compose window, the Outbox).
    /// - Returns: The `darkening` argument of `treatment`.
    public static func darkening(setting: Bool, showsOriginal: Bool = false) -> Bool {
        setting && !showsOriginal
    }

    /// Whether a message offers the "Show Original" button: its body would
    /// be darkened with the setting as it is (light-only HTML, a dark colour
    /// set, the setting on), whether or not its original is shown right now.
    ///
    /// - Parameters:
    ///   - activeSet: The colour set the reading pane is drawn with.
    ///   - needsLightPaper: The core's verdict that the HTML is light-only.
    ///   - setting: `AppearanceSettings.darkensLightEmails`.
    /// - Returns: Whether the button is shown.
    public static func offersOriginal(activeSet: ColorSet, needsLightPaper: Bool, setting: Bool) -> Bool {
        switch treatment(activeSet: activeSet, needsLightPaper: needsLightPaper, darkening: setting) {
        case .darkened:
            return true
        case .asIs, .paper:
            return false
        }
    }

    /// The per-message button's tooltip: what a click does. Its name stays, as it shows whether it is on.
    ///
    /// - Parameter showsOriginal: Whether the message's original is shown.
    /// - Returns: "Show Darkened" for a shown original, else "Show Original".
    public static func toggleTitle(showsOriginal: Bool) -> String {
        showsOriginal ? showDarkenedTitle : showOriginalTitle
    }

    /// Decide how a body is shown.
    ///
    /// - Parameters:
    ///   - activeSet: The colour set the reading pane is drawn with.
    ///   - needsLightPaper: The core's verdict that the HTML is light-only.
    ///   - darkening: Whether light-only mail is darkened rather than put on
    ///     the paper card.
    /// - Returns: `.asIs` in a light set and for mail that is not light-only;
    ///   for light-only mail in a dark set `.darkened`, or `.paper` with
    ///   darkening off.
    public static func treatment(activeSet: ColorSet, needsLightPaper: Bool, darkening: Bool) -> BodyTreatment {
        switch activeSet.scheme {
        case .light:
            return .asIs
        case .dark:
            guard needsLightPaper else { return .asIs }
            return darkening ? .darkened : .paper
        }
    }

    /// Decide whether a body goes on the paper card.
    ///
    /// - Parameters:
    ///   - activeSet: The colour set the reading pane is drawn with.
    ///   - needsLightPaper: The core's verdict that the HTML is light-only.
    ///   - darkening: Whether light-only mail is darkened instead.
    /// - Returns: `true` only for light-only HTML while the active set is a
    ///   dark one and darkening is off.
    public static func usesPaper(activeSet: ColorSet, needsLightPaper: Bool, darkening: Bool) -> Bool {
        switch treatment(activeSet: activeSet, needsLightPaper: needsLightPaper, darkening: darkening) {
        case .paper:
            return true
        case .asIs, .darkened:
            return false
        }
    }

    /// The colour of the surface a body is drawn on (the reading pane, the
    /// Outbox pane and the compose window's card are all bg/surface): what
    /// a darkened body's white turns into.
    ///
    /// - Parameter activeSet: The colour set the pane is drawn with.
    /// - Returns: The set's bg/surface colour.
    public static func paneColor(in activeSet: ColorSet) -> ThemeColor {
        activeSet[.bgSurface]
    }
}
