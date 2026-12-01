import CoreGraphics

/// The appearance the reading pane is drawn in.
public enum ReadingAppearance: Sendable, CaseIterable {
    /// The light appearance (aqua).
    case light
    /// The dark appearance (dark aqua).
    case dark
}

/// Whether a message body sits on the light "paper" card (Figma "Reading
/// view, HTML mail on paper — Dark", node "HTML paper"): HTML mail that
/// declares no dark support is shown in the dark appearance on a white card,
/// rendered with the light colour scheme and dimmed to 90% brightness.
/// With themes, the card applies whenever the active colour set is a dark
/// one (the theme's dark set, or the one set of a dark-only theme file). A
/// light set, plain text, Markdown-authored mail and HTML that declares dark
/// support are drawn straight on the pane.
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

    /// Decide whether a body goes on the paper card.
    ///
    /// - Parameters:
    ///   - activeSet: The colour set the reading pane is drawn with.
    ///   - needsLightPaper: The core's verdict that the HTML is light-only.
    /// - Returns: `true` only for light-only HTML while the active set is a dark one.
    public static func usesPaper(activeSet: ColorSet, needsLightPaper: Bool) -> Bool {
        switch activeSet.scheme {
        case .light:
            return false
        case .dark:
            return needsLightPaper
        }
    }
}
