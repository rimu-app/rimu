import SwiftUI

/// Shide's type scale in SF Pro (the system font), after the Figma text styles.
public enum Typography {
    /// 17 semibold: the reading pane subject.
    public static let title: Font = .system(size: 17, weight: .semibold)
    /// 13 semibold: unread senders.
    public static let headline: Font = .system(size: 13, weight: .semibold)
    /// 13 medium: subjects in the list.
    public static let bodyMedium: Font = .system(size: 13, weight: .medium)
    /// 13 regular: default UI text.
    public static let body: Font = .system(size: 13)
    /// 12 regular: previews and snippets.
    public static let callout: Font = .system(size: 12)
    /// 11 regular: dates, counts, the status line.
    public static let caption: Font = .system(size: 11)
    /// 11 semibold: sidebar section titles.
    public static let section: Font = .system(size: 11, weight: .semibold)
}
