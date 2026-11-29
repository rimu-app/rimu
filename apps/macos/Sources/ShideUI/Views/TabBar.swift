import SwiftUI

/// The Figma "Tab bar" (81:7803), under the toolbar across the main area:
/// 39 high including a 1 pt bottom border/subtle, bg/window, padding
/// 4/12/4/12, tabs 4 apart and centred. Tab 1 is the mailbox (its icon and
/// title, ⌘1, no close button), then one tab per mail tab (icon/mail and
/// the subject). Shown only while a mail tab is open.
struct TabBar: View {
    /// The main window model.
    let model: AppModel

    /// The mailbox tab and the mail tabs, scrolling sideways when they overflow.
    var body: some View {
        VStack(spacing: 0) {
            tabs
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .frame(height: 39)
        .frame(maxWidth: .infinity)
        .background(Palette.window)
    }

    /// The tabs row (38 high above the border).
    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                TabBarItem(
                    icon: model.mailboxTabIcon,
                    title: model.mailboxTabTitle,
                    key: "⌘1",
                    isActive: model.tabs.active == nil,
                    onSelect: { model.tabs.selectMailbox() },
                    onClose: nil
                )
                ForEach(model.tabs.tabs) { tab in
                    TabBarItem(
                        icon: .mail,
                        title: tab.title,
                        key: model.tabs.shortcutNumber(of: tab).flatMap { $0 <= 9 ? "⌘\($0)" : nil },
                        isActive: model.tabs.active === tab,
                        onSelect: { model.tabs.activate(tab) },
                        onClose: { model.tabs.close(tab) }
                    )
                }
            }
            .padding(.top, 4)
            .padding(.trailing, 12)
            .padding(.bottom, 4)
            .padding(.leading, 12)
            .frame(height: 38)
        }
        .scrollIndicators(.never)
        .frame(height: 38)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Figma "Tab" (78:229): 220 wide, radius 6, padding 5/6/5/10, 8 apart:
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
    /// Shows the tab.
    let onSelect: () -> Void
    /// Closes the tab; `nil` for the mailbox tab, which has no close icon.
    let onClose: (() -> Void)?

    /// The tab.
    var body: some View {
        HStack(spacing: 8) {
            IconView(icon, size: 14)
                .frame(width: 14, height: 14)
            Text(title)
                .font(isActive ? Typography.bodyMedium : Typography.body)
                .foregroundStyle(isActive ? Palette.textPrimary : Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 18)
            if let key {
                Text(key)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: 14)
            }
            if let onClose {
                Button(action: onClose) {
                    IconView(.x, size: 12, color: Palette.textTertiary)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close \(title)")
            }
        }
        .padding(.top, 5)
        .padding(.trailing, 6)
        .padding(.bottom, 5)
        .padding(.leading, 10)
        .frame(width: 220, height: isActive ? 30 : 28)
        .background(isActive ? Palette.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? [.isSelected, .isButton] : [.isButton])
    }
}
