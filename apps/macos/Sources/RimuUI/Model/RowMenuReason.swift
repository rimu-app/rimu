import AppKit

/// The size of a menu's reason line (Figma "Folder levels", "When labels
/// can’t be changed"): Caption, wrapping, 14 a line, 4 above and 2 below, 8
/// at the sides. The height is worked out before the menu is drawn, because
/// the menu's place in the window depends on it. Pure.
public enum RowMenuReason {
    /// The space above the words.
    static let top: CGFloat = 4
    /// The space below the words.
    static let bottom: CGFloat = 2
    /// The space at each side of the words.
    static let side: CGFloat = 8

    /// The width the words wrap in.
    ///
    /// - Parameter scale: The text size's factor (1 at Default).
    /// - Returns: The menu's width without its padding and the sides.
    static func textWidth(scale: CGFloat) -> CGFloat {
        RowMenu.width(scale: scale) - 2 * (RowMenu.padding + side)
    }

    /// The height of one line of the words.
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The height (14 at Default).
    static func lineHeight(scale: CGFloat) -> CGFloat {
        TextScale.scaled(14, by: scale)
    }

    /// The font the words are drawn in (Caption).
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The font.
    private static func font(scale: CGFloat) -> NSFont {
        .systemFont(ofSize: Typography.size(11, factor: scale))
    }

    /// What is added between two lines so that each takes `lineHeight`.
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The space, never negative.
    static func lineSpacing(scale: CGFloat) -> CGFloat {
        max(0, lineHeight(scale: scale) - NSLayoutManager().defaultLineHeight(for: font(scale: scale)))
    }

    /// The number of lines the words take.
    ///
    /// - Parameters:
    ///   - text: The words.
    ///   - scale: The text size's factor.
    /// - Returns: The number, at least 1.
    static func lines(of text: String, scale: CGFloat) -> Int {
        let font: NSFont = font(scale: scale)
        let words: NSAttributedString = NSAttributedString(
            string: text, attributes: [.font: font, .kern: TextScale.scaled(0.06, by: scale)])
        let bounds: CGRect = words.boundingRect(
            with: CGSize(width: textWidth(scale: scale), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
        return max(1, Int((bounds.height / NSLayoutManager().defaultLineHeight(for: font)).rounded()))
    }

    /// The height of the whole line in the menu.
    ///
    /// - Parameters:
    ///   - text: The words.
    ///   - scale: The text size's factor (1 at Default).
    /// - Returns: The height (34 for two lines at Default).
    static func height(of text: String, scale: CGFloat) -> CGFloat {
        top + CGFloat(lines(of: text, scale: scale)) * lineHeight(scale: scale) + bottom
    }
}
