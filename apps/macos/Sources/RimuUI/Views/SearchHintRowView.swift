import SwiftUI

/// One row of the search hint panel, radius 8, bg/selected when selected and
/// bg/hover under the pointer. Operator and value rows (padding 5/10, 10
/// apart): a 250 pt column of code chips (6 apart), then the description
/// (Body, text/secondary). People rows (padding 6/10, 10 apart): a 24 pt
/// initials avatar, the name (Body) and the address (Caption, text/tertiary).
/// A press chooses the row at once: the search field loses the keyboard on
/// mouse-down, which would close the panel before a click completed.
struct SearchHintRowView: View {
    /// The row.
    let row: SearchHintRow
    /// Whether it is the selected row.
    let isSelected: Bool
    /// Chooses it.
    let onChoose: () -> Void
    /// Whether the pointer is over it.
    @State private var isHovered: Bool = false
    /// Whether the current press already chose it.
    @State private var isPressed: Bool = false

    /// The row.
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else {
                            return
                        }
                        isPressed = true
                        onChoose()
                    }
                    .onEnded { _ in isPressed = false }
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { onChoose() }
    }

    /// The row's background.
    private var fill: Color {
        if isSelected {
            return Palette.selected
        }
        return isHovered ? Palette.hover : Color.clear
    }

    /// The row's texts.
    @ViewBuilder
    private var content: some View {
        if let person = row.person {
            HStack(spacing: 10) {
                Text(MessageFromRow.initials(of: person.name))
                    .font(.system(size: Typography.size(8.25), weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: Metrics.scaled(24), height: Metrics.scaled(24))
                    .background(Palette.inset, in: Circle())
                Text(person.name)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // The name keeps its width before the address does, and
                    // is itself cut short only when it alone is wider than
                    // the row (a fixed size pushed the row out of its card).
                    .layoutPriority(1)
                Text(person.email)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.faintText(isSelected: isSelected))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .frame(height: Metrics.scaled(36))
        } else {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(row.chips, id: \.self) { chip in
                        CodeChip(text: chip)
                    }
                }
                .frame(width: Metrics.scaled(250), alignment: .leading)
                if let detail = row.detail {
                    Text(detail)
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 10)
            .frame(height: Metrics.scaled(32))
        }
    }
}

/// A code chip of the hint panel: Mono (JetBrains Mono 12.5 on a 20 pt
/// line), text/primary on bg/inset, radius 4, padding 1/6.
struct CodeChip: View {
    /// The code.
    let text: String

    /// The chip.
    var body: some View {
        Text(text)
            .font(Font(Typography.markdownEditorFont()))
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .fixedSize()
            .frame(height: Metrics.scaled(20))
            .padding(.vertical, 1)
            .padding(.horizontal, 6)
            .background(Palette.inset, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
