import SwiftUI

/// The Figma "Sidebar item": 28 high, radius 6, padding 5/8, a 16 pt leading
/// slot, 8 pt gap, the label (Regular 13, Medium when selected) and a
/// right-aligned unread count (Caption, hidden at zero).
struct SidebarItem<Leading: View>: View {
    /// The label.
    let title: String
    /// The unread count; hidden at zero.
    let count: UInt32
    /// Whether this row is selected.
    let isSelected: Bool
    /// The tooltip, if any.
    var tooltip: String?
    /// What selecting the row does.
    let action: () -> Void
    /// The 16 pt leading icon or dot.
    @ViewBuilder let leading: () -> Leading

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row as a plain button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading()
                    .frame(width: 16, height: 16)
                Text(title)
                    .font(isSelected ? Typography.bodyMedium : Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 18)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: 14)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(height: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tooltip ?? title)
        .accessibilityLabel(count > 0 ? "\(title), \(count) unread" : title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// bg/selected when selected, bg/hover under the pointer, else none.
    private var background: Color {
        if isSelected {
            return Palette.selected
        }
        return hovering ? Palette.hover : Color.clear
    }
}

/// The Figma sidebar section header: Semibold 11/14, tracking 0.3,
/// text/tertiary, padding 14 top (8 for the small "Folders"/"Labels" header
/// inside an account), 4 bottom, 8 left.
struct SidebarSectionHeader: View {
    /// The header text, not uppercased.
    let title: String
    /// The padding above the text.
    var topPadding: CGFloat = 14

    /// The header block.
    var body: some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: 14)
            .padding(.top, topPadding)
            .padding(.bottom, 4)
            .padding(.leading, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
