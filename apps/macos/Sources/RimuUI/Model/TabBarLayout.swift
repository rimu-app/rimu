import CoreGraphics

/// How the tab bar fits its tabs (Figma "Tabs · many tabs" 123:9920): tabs
/// share the width from 220 down to 124, 4 apart. When they are narrower
/// than 220 a 28 pt "All tabs" menu button follows them (4 apart). Below 160
/// the "⌘n" key hides and the close icon shows only on the active tab and
/// under the pointer. Past 124 the bar scrolls.
public struct TabBarLayout: Equatable, Sendable {
    /// The widest a tab gets.
    public static let maxWidth: CGFloat = 220
    /// The narrowest a tab gets; past it the bar scrolls.
    public static let minWidth: CGFloat = 124
    /// Below this width tabs drop their key and most close icons.
    public static let compactWidth: CGFloat = 160
    /// The gap between tabs (and before the menu button).
    public static let gap: CGFloat = 4
    /// The menu button's width.
    public static let menuWidth: CGFloat = 28

    /// The width of each tab.
    public let tabWidth: CGFloat
    /// Whether the "All tabs" menu button shows.
    public let showsMenu: Bool
    /// Whether the tabs need more room than there is (the bar scrolls).
    public let scrolls: Bool

    /// The menu button's width at the layout's text size.
    public let menuButtonWidth: CGFloat
    /// The width below which tabs drop their key, at the layout's text size.
    private let compactBelow: CGFloat

    /// Lay out tabs in the room inside the bar's padding. The tab widths and
    /// the menu button grow with the text (`scale`); the gap does not.
    ///
    /// - Parameters:
    ///   - available: The width inside the bar's 12 pt side padding.
    ///   - count: The tabs, the mailbox tab included.
    ///   - scale: The text size's factor (1 at Default).
    public init(available: CGFloat, count: Int, scale: CGFloat = 1) {
        let widest: CGFloat = TextScale.scaled(Self.maxWidth, by: scale)
        let narrowest: CGFloat = TextScale.scaled(Self.minWidth, by: scale)
        let menu: CGFloat = TextScale.scaled(Self.menuWidth, by: scale)
        menuButtonWidth = menu
        compactBelow = TextScale.scaled(Self.compactWidth, by: scale)
        let tabs: CGFloat = CGFloat(max(count, 1))
        let gaps: CGFloat = (tabs - 1) * Self.gap
        if tabs * widest + gaps <= available {
            tabWidth = widest
            showsMenu = false
            scrolls = false
            return
        }
        let room: CGFloat = available - menu - Self.gap
        let shared: CGFloat = (room - gaps) / tabs
        tabWidth = min(widest, max(narrowest, shared))
        showsMenu = true
        scrolls = shared < narrowest
    }

    /// Whether tabs show their "⌘n" key.
    public var showsKeys: Bool {
        tabWidth >= compactBelow
    }

    /// Whether a closable tab shows its close icon.
    ///
    /// - Parameters:
    ///   - isActive: Whether it is the shown tab.
    ///   - isHovered: Whether the pointer is over it.
    /// - Returns: Always at full width; else only when active or hovered.
    public func showsClose(isActive: Bool, isHovered: Bool) -> Bool {
        showsKeys || isActive || isHovered
    }
}
