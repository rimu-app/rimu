import SwiftUI

/// The Figma "Account row" (78:422): 28 high, radius 6, padding 0/8/0/2,
/// 4 apart: a 12 pt disclosure chevron (right when collapsed, down when
/// expanded), the 16 pt account icon, a 2 pt gap, the name (Body,
/// text/primary, filling) and the inbox's unread count (Caption,
/// text/tertiary, hidden at zero). Clicking only expands or collapses it.
struct SidebarAccountRow: View {
    /// The account's name.
    let title: String
    /// The unread count of the account's inbox; hidden at zero.
    let count: UInt32
    /// The account's sidebar position (picks its icon).
    let index: Int
    /// Whether the account's mailboxes are shown.
    let isExpanded: Bool
    /// The tooltip (the account's address).
    let tooltip: String
    /// Expands or collapses the account.
    let action: () -> Void

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row as a plain button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                IconView(isExpanded ? .chevronDown : .chevronRight, size: Metrics.scaled(12))
                    .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                AccountIconView(index: index)
                    .scaleEffect(Metrics.factor)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                Color.clear.frame(width: 2, height: 1)
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.scaled(18))
                if count > 0 {
                    Text("\(count)")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: Metrics.scaled(14))
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, 8)
            .frame(height: Metrics.scaled(28))
            .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tooltip)
        .accessibilityLabel(count > 0 ? "\(title), \(count) unread" : title)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}
