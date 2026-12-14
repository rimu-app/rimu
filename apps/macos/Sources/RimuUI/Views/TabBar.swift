import SwiftUI

/// The Figma "Tab bar" (81:7803), under the toolbar across the main area:
/// 39 high including a 1 pt bottom border/subtle, bg/window, padding
/// 4/12/4/12, tabs 4 apart and centred. Tab 1 is the mailbox (its icon and
/// title, ⌘1, no close button), then one tab per mail tab (icon/mail and
/// the subject). Shown only while a mail tab is open. With many tabs
/// (Figma 123:9920) they share the width down to 124 (`TabBarLayout`), an
/// "All tabs" menu button follows them, and past 124 they scroll, keeping
/// the shown tab in view.
struct TabBar: View {
    /// The main window model.
    let model: AppModel
    /// Whether the system asks for less motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool

    /// The tabs and the menu button above the border.
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let layout: TabBarLayout = TabBarLayout(
                    available: proxy.size.width - 24, count: model.tabs.tabs.count + 1, scale: Metrics.factor)
                HStack(spacing: TabBarLayout.gap) {
                    tabs(layout)
                    if layout.showsMenu {
                        allTabsMenu
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 12)
                .frame(width: proxy.size.width, height: Metrics.scaled(38), alignment: .leading)
            }
            .frame(height: Metrics.scaled(38))
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .frame(height: Metrics.scaled(38) + 1)
        .frame(maxWidth: .infinity)
        .background(Palette.window)
    }

    /// The tabs, in a sideways scroll view that keeps the shown tab visible.
    ///
    /// - Parameter layout: The widths and what each tab shows.
    /// - Returns: The tabs.
    private func tabs(_ layout: TabBarLayout) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: TabBarLayout.gap) {
                    TabBarItem(
                        icon: model.mailboxTabIcon,
                        title: model.mailboxTabTitle,
                        key: "⌘1",
                        isActive: model.tabs.active == nil,
                        layout: layout,
                        onSelect: { model.tabs.selectMailbox() },
                        onClose: nil
                    )
                    .id(TabBar.mailboxID)
                    ForEach(model.tabs.tabs) { tab in
                        TabBarItem(
                            icon: .mail,
                            title: tab.title,
                            key: model.tabs.shortcutNumber(of: tab).map { "⌘\($0)" },
                            isActive: model.tabs.active === tab,
                            layout: layout,
                            onSelect: { model.tabs.activate(tab) },
                            onClose: { model.tabs.close(tab) }
                        )
                        .id(tab.id)
                    }
                }
                .frame(height: Metrics.scaled(30))
            }
            .scrollIndicators(.never)
            .scrollDisabled(!layout.scrolls)
            .onChange(of: model.tabs.active?.id, initial: true) { _, id in
                withAnimation(Motion.animation(.easeOut(duration: 0.15), reduce: reduceMotion)) {
                    proxy.scrollTo(id ?? TabBar.mailboxID)
                }
            }
        }
    }

    /// The "All tabs" button: an Icon button with icon/chevron-down that
    /// opens the All tabs menu (`TabsMenuView`); State=Active (bg/selected)
    /// while the menu is open.
    private var allTabsMenu: some View {
        Button {
            if model.tabs.isMenuOpen {
                model.tabs.closeMenu()
            } else {
                model.tabs.openMenu()
            }
        } label: {
            IconView(.chevronDown, size: Metrics.scaled(16))
                .padding(6)
                .frame(width: Metrics.scaled(28), height: Metrics.scaled(28))
                .background(
                    model.tabs.isMenuOpen ? Palette.selected : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("All tabs")
        .menuOpenerAccessibility(isOpen: model.tabs.isMenuOpen)
    }

    /// The scroll id of the mailbox tab.
    static let mailboxID: UUID = UUID()
}

/// The Figma "Tab" (78:229): 220 wide (down to 124 with many tabs), radius 6, padding 5/6/5/10, 8 apart:
/// a 14 pt icon, the title (filling, one line, truncated), the key
/// ("⌘2", Caption, text/tertiary) and a 12 pt close icon. Active: bg/surface,
/// a 1 pt inside border/subtle stroke, 30 high, Body Medium text/primary.
/// Inactive: no fill, 28 high, Body text/secondary.
struct TabBarItem: View {
    /// The 14 pt icon.
    let icon: Icon
    /// The title.
    let title: String
    /// The shortcut shown ("⌘2"), if any.
    let key: String?
    /// Whether this tab is shown.
    let isActive: Bool
    /// The bar's layout: the tab width and whether keys and close icons show.
    let layout: TabBarLayout
    /// Shows the tab.
    let onSelect: () -> Void
    /// Closes the tab; `nil` for the mailbox tab, which has no close icon.
    let onClose: (() -> Void)?

    /// Whether the pointer is over the tab (narrow tabs show close then).
    @State private var hovering: Bool = false

    /// The tab.
    var body: some View {
        HStack(spacing: 8) {
            IconView(icon, size: Metrics.scaled(14))
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            Text(title)
                .font(isActive ? Typography.bodyMedium : Typography.body)
                .foregroundStyle(isActive ? Palette.textPrimary : Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            if let key, layout.showsKeys {
                Text(key)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
            if let onClose, layout.showsClose(isActive: isActive, isHovered: hovering) {
                Button(action: onClose) {
                    IconView(.x, size: Metrics.scaled(12), color: Palette.textTertiary)
                        .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                        // A 24 pt target; the layout frame stays 12 pt.
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close \(title)")
            }
        }
        .padding(.top, 5)
        .padding(.trailing, 6)
        .padding(.bottom, 5)
        .padding(.leading, 10)
        .frame(width: layout.tabWidth, height: Metrics.scaled(isActive ? 30 : 28))
        .background(isActive ? Palette.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        // One element: the close button shows only on hover, so it is an action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction(.default, onSelect)
        .modifier(CloseTabAction(onClose: onClose))
    }
}

/// Adds the "Close Tab" accessibility action to a tab that can be closed.
private struct CloseTabAction: ViewModifier {
    /// Closes the tab; `nil` for the mailbox tab, which gets no action.
    let onClose: (() -> Void)?

    /// The tab with its action.
    ///
    /// - Parameter content: The tab.
    /// - Returns: The tab, with "Close Tab" when it can be closed.
    func body(content: Content) -> some View {
        if let onClose {
            content.accessibilityAction(named: "Close Tab", onClose)
        } else {
            content
        }
    }
}
