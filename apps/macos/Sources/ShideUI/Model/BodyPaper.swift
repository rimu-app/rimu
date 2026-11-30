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
/// Light appearance, plain text, Markdown-authored mail and HTML that
/// declares dark support are drawn straight on the pane.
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
    ///   - appearance: The reading pane's appearance.
    ///   - needsLightPaper: The core's verdict that the HTML is light-only.
    /// - Returns: `true` only in the dark appearance for light-only HTML.
    public static func usesPaper(appearance: ReadingAppearance, needsLightPaper: Bool) -> Bool {
        switch appearance {
        case .light:
            return false
        case .dark:
            return needsLightPaper
        }
    }
}
