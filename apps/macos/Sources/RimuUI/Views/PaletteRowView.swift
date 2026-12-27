import SwiftUI

/// The Figma "Palette row" (component 6:132), shared by the command palette
/// and the All tabs menu: padding 8/12, 10 apart, radius 8; a 16 pt icon
/// (text/secondary, text/primary when selected), the title (Body,
/// text/primary, one line, filling), an optional detail (Caption,
/// text/tertiary), the keycap and, when `checked` (the Label picker's
/// assigned labels), icon/check in text/accent at the trailing edge.
/// Selected: bg/selected; hovered: bg/hover.
struct PaletteRowView: View {
    /// The row's look.
    enum State: Equatable {
        /// No fill.
        case normal
        /// bg/selected, the icon in text/primary.
        case selected
        /// bg/hover (pointer or keyboard focus in the tabs menu).
        case hovered
    }

    /// The icon.
    let icon: Icon
    /// The title.
    let title: String
    /// A quiet detail after the title (an unavailable command's reason), if any.
    var detail: String?
    /// The keycap text, if any.
    var key: String?
    /// The look.
    var state: State = .normal
    /// Whether the trailing check shows.
    var checked: Bool = false
    /// The sidebar position of the account whose icon or shape stands in the icon's place, if any.
    var accountIndex: Int?

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            leading
                .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail {
                Text(detail)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.faintText(isSelected: state == .selected))
                    .lineLimit(1)
            }
            if let key {
                Keycap(text: key)
            }
            if checked {
                IconView(.check, size: Metrics.scaled(16), color: Palette.textAccent)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                    .accessibilityLabel("Assigned")
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }

    /// The icon, or the account's.
    @ViewBuilder private var leading: some View {
        if let accountIndex {
            AccountIconView(index: accountIndex)
                .scaleEffect(Metrics.factor)
        } else {
            IconView(icon, size: Metrics.scaled(16), color: state == .selected ? Palette.textPrimary : Palette.textSecondary)
        }
    }

    /// The fill for the state.
    private var fill: Color {
        switch state {
        case .normal:
            return Color.clear
        case .selected:
            return Palette.selected
        case .hovered:
            return Palette.hover
        }
    }
}
