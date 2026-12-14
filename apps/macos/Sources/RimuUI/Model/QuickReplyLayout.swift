import CoreGraphics
import Foundation

/// Sizes and copy of the Figma "Quick reply" box that are worth testing.
public enum QuickReplyLayout {
    /// The body's padding above and below the text.
    public static let bodyVerticalPadding: CGFloat = 12
    /// The body's smallest height.
    public static let minimumBodyHeight: CGFloat = 84

    /// The body's height: it hugs the text (plus padding) from 84 up to half
    /// the reading pane's height, then the text scrolls.
    ///
    /// - Parameters:
    ///   - textHeight: The laid-out height of the text.
    ///   - paneHeight: The reading pane's visible height (0 before it is known).
    ///   - scale: The text size factor the smallest height grows with (1 at Default).
    /// - Returns: The body height.
    public static func bodyHeight(textHeight: CGFloat, paneHeight: CGFloat, scale: CGFloat = 1) -> CGFloat {
        let minimum: CGFloat = TextScale.scaled(minimumBodyHeight, by: scale)
        let wanted: CGFloat = max(minimum, textHeight + 2 * bodyVerticalPadding)
        guard paneHeight > 0 else {
            return wanted
        }
        return min(wanted, max(minimum, paneHeight / 2))
    }

    /// The context row's text: "Replying to Mira Chen · Nov 26".
    ///
    /// - Parameters:
    ///   - sender: The answered message's sender as shown in the thread.
    ///   - date: Its date as shown in the list.
    /// - Returns: The line.
    public static func context(sender: String, date: String) -> String {
        "Replying to \(sender) · \(date)"
    }
}
