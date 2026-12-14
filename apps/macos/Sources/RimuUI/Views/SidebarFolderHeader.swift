import SwiftUI

/// The Figma "Sidebar section header" (143:228) over an account's labels or
/// folders: 24 high, radius 6, padding 0/8/0/4, 4 apart; a 12 pt chevron
/// (down when open, right when closed; text/tertiary), the title in Section
/// style (text/tertiary, text/secondary under the pointer, on bg/hover) and,
/// while closed, the number of labels on the right (Caption, text/tertiary).
/// Clicking anywhere on it opens or closes the list.
struct SidebarFolderHeader: View {
    /// "Labels" or "Folders".
    let title: String
    /// The number of labels or folders (shown while closed).
    let count: Int
    /// Whether the list is open.
    let isExpanded: Bool
    /// Opens or closes the list.
    let action: () -> Void

    /// Whether the pointer is over the header.
    @State private var hovering: Bool = false

    /// The header as a plain button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                IconView(isExpanded ? .chevronDown : .chevronRight, size: Metrics.scaled(12), color: Palette.textTertiary)
                    .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                Text(title)
                    .font(Typography.section)
                    .tracking(Typography.sectionTracking)
                    .foregroundStyle(hovering ? Palette.textSecondary : Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.scaled(14))
                if !isExpanded {
                    Text("\(count)")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: Metrics.scaled(14))
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .frame(height: Metrics.scaled(24))
            .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(isExpanded ? title : "\(title), \(count)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
    }
}
