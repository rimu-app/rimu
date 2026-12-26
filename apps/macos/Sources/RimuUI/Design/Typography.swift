import AppKit
import SwiftUI

/// Rimu's type scale in SF Pro (the system font), after the Figma text styles.
///
/// Figma line heights (18 for 13 pt, 14 for 11 pt, 16 for 12 pt, 22 for 14
/// and 17 pt) are applied by the views as fixed text frame heights, through
/// `Metrics.scaled`.
///
/// Every size here follows the text size (Settings › Appearance; see
/// `TextScale`): each font is made on read at the designed size times the
/// active factor, rounded to half a point, so a body that uses one re-renders
/// when the size changes. At Default the sizes are exactly the designed ones.
public enum Typography {
    /// Title: Semibold 17/22, tracking -0.2. The reading pane subject.
    public static var title: Font { .system(size: size(17), weight: .semibold) }
    /// Headline: Semibold 13/18. Read senders in the list, the toolbar title.
    public static var headline: Font { .system(size: size(13), weight: .semibold) }
    /// Headline Bold: Bold 13/18. Unread senders in the list.
    public static var headlineBold: Font { .system(size: size(13), weight: .bold) }
    /// Body Medium: Medium 13/18. Unread subjects, the selected sidebar item, buttons.
    public static var bodyMedium: Font { .system(size: size(13), weight: .medium) }
    /// Body: Regular 13/18. Default UI text.
    public static var body: Font { .system(size: size(13)) }
    /// Callout: Regular 12/16. Previews and snippets.
    public static var callout: Font { .system(size: size(12)) }
    /// Caption: Regular 11/14, tracking 0.06. Dates, counts, the status line.
    public static var caption: Font { .system(size: size(11)) }
    /// Caption Medium: Medium 11/14, tracking 0.06. Keycaps, avatar initials.
    public static var captionMedium: Font { .system(size: size(11), weight: .medium) }
    /// Icon Title: Regular 10/12. The titles under icons.
    public static var iconTitle: Font { .system(size: size(10)) }
    /// Section: Semibold 11/14, tracking 0.3. Sidebar and list group headers (not uppercased).
    public static var section: Font { .system(size: size(11), weight: .semibold) }
    /// Reading: Regular 14/22. Message bodies (the web view sets its own).
    /// Not scaled: email bodies keep the Settings › Reading size.
    public static let reading: Font = .system(size: 14)

    /// Tracking of Caption and Caption Medium.
    public static var captionTracking: CGFloat { scaledTracking(0.06) }
    /// Tracking of Section.
    public static var sectionTracking: CGFloat { scaledTracking(0.3) }
    /// Tracking of Title.
    public static var titleTracking: CGFloat { scaledTracking(-0.2) }

    /// A designed point size at the active text size.
    ///
    /// - Parameter base: The size at Default.
    /// - Returns: The size, rounded to half a point; `base` itself at Default.
    public static func size(_ base: CGFloat) -> CGFloat {
        TextScale.scaled(base, by: TextScale.shared.factor)
    }

    /// A designed point size at a given factor (for tests and calculators).
    ///
    /// - Parameters:
    ///   - base: The size at Default.
    ///   - factor: The text size's factor.
    /// - Returns: The size, rounded to half a point; `base` itself at 1.
    public static func size(_ base: CGFloat, factor: CGFloat) -> CGFloat {
        TextScale.scaled(base, by: factor)
    }

    /// A tracking value in proportion to the text (not rounded: it is a
    /// fraction of a point).
    ///
    /// - Parameter base: The tracking at Default.
    /// - Returns: The tracking; `base` itself at Default.
    private static func scaledTracking(_ base: CGFloat) -> CGFloat {
        let factor: CGFloat = TextScale.shared.factor
        return factor == 1 ? base : base * factor
    }
}

extension Typography {
    /// The message body editor's font: SF Pro 14, the Reading text style,
    /// at the text size (writing is part of compose, which follows it).
    ///
    /// The one place that sets how a message being written looks: the quick
    /// reply, the compose window's Markdown pane and the signature editor all
    /// read it (with `messageEditorLineHeight`), so they cannot drift apart.
    /// Zen is the one exception, with its own larger `zenEditorFont`.
    ///
    /// - Returns: The font.
    @MainActor
    public static func messageEditorFont() -> NSFont {
        .systemFont(ofSize: size(14))
    }

    /// The message body editor's fixed line height, for `messageEditorFont`.
    public static var messageEditorLineHeight: CGFloat { Metrics.scaled(22) }

    /// The Mono text style: JetBrains Mono 12.5 (Figma) when installed,
    /// else the system monospaced font at the same size, at the text size.
    /// For code chips and raw error text, not for the message editors (see
    /// `messageEditorFont`).
    ///
    /// - Returns: The font.
    @MainActor
    public static func markdownEditorFont() -> NSFont {
        let points: CGFloat = size(12.5)
        return NSFont(name: "JetBrainsMono-Regular", size: points) ?? .monospacedSystemFont(ofSize: points, weight: .regular)
    }

    /// The Zen body font: SF Pro 18 (Figma "Zen compose", on a 30 pt line),
    /// at the text size.
    ///
    /// - Returns: The font.
    @MainActor
    public static func zenEditorFont() -> NSFont {
        .systemFont(ofSize: size(18))
    }

    /// A system font at a designed size and the active text size, for
    /// AppKit text (date fields, address fields, labels drawn by AppKit).
    ///
    /// - Parameters:
    ///   - base: The size at Default.
    ///   - weight: The weight.
    /// - Returns: The font.
    @MainActor
    public static func nsSystemFont(_ base: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size(base), weight: weight)
    }
}
