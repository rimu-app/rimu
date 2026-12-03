import AppKit
import SwiftUI

/// Kitte's type scale in SF Pro (the system font), after the Figma text styles.
///
/// Figma line heights (18 for 13 pt, 14 for 11 pt, 16 for 12 pt, 22 for 14
/// and 17 pt) are applied by the views as fixed text frame heights.
public enum Typography {
    /// Title: Semibold 17/22, tracking -0.2. The reading pane subject.
    public static let title: Font = .system(size: 17, weight: .semibold)
    /// Headline: Semibold 13/18. Read senders in the list, the toolbar title.
    public static let headline: Font = .system(size: 13, weight: .semibold)
    /// Headline Bold: Bold 13/18. Unread senders in the list.
    public static let headlineBold: Font = .system(size: 13, weight: .bold)
    /// Body Medium: Medium 13/18. Unread subjects, the selected sidebar item, buttons.
    public static let bodyMedium: Font = .system(size: 13, weight: .medium)
    /// Body: Regular 13/18. Default UI text.
    public static let body: Font = .system(size: 13)
    /// Callout: Regular 12/16. Previews and snippets.
    public static let callout: Font = .system(size: 12)
    /// Caption: Regular 11/14, tracking 0.06. Dates, counts, the status line.
    public static let caption: Font = .system(size: 11)
    /// Caption Medium: Medium 11/14, tracking 0.06. Keycaps, avatar initials.
    public static let captionMedium: Font = .system(size: 11, weight: .medium)
    /// Section: Semibold 11/14, tracking 0.3. Sidebar and list group headers (not uppercased).
    public static let section: Font = .system(size: 11, weight: .semibold)
    /// Reading: Regular 14/22. Message bodies (the web view sets its own).
    public static let reading: Font = .system(size: 14)

    /// Tracking of Caption and Caption Medium.
    public static let captionTracking: CGFloat = 0.06
    /// Tracking of Section.
    public static let sectionTracking: CGFloat = 0.3
    /// Tracking of Title.
    public static let titleTracking: CGFloat = -0.2
}

extension Typography {
    /// The message body editor's font: SF Pro 14, the Reading text style.
    ///
    /// The one place that sets how a message being written looks: the quick
    /// reply, the compose window's Markdown pane and the signature editor all
    /// read it (with `messageEditorLineHeight`), so they cannot drift apart.
    /// Zen is the one exception, with its own larger `zenEditorFont`.
    ///
    /// - Returns: The font.
    @MainActor
    public static func messageEditorFont() -> NSFont {
        .systemFont(ofSize: 14)
    }

    /// The message body editor's fixed line height, for `messageEditorFont`.
    public static let messageEditorLineHeight: CGFloat = 22

    /// The Mono text style: JetBrains Mono 12.5 (Figma) when installed,
    /// else the system monospaced font at the same size. For code chips and
    /// raw error text, not for the message editors (see `messageEditorFont`).
    ///
    /// - Returns: The font.
    @MainActor
    public static func markdownEditorFont() -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: 12.5) ?? .monospacedSystemFont(ofSize: 12.5, weight: .regular)
    }

    /// The Zen body font: SF Pro 18 (Figma "Zen compose", on a 30 pt line).
    ///
    /// - Returns: The font.
    @MainActor
    public static func zenEditorFont() -> NSFont {
        .systemFont(ofSize: 18)
    }
}
