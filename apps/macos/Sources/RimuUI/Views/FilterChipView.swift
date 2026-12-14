import SwiftUI

/// The Figma "Filter chip" (5:63): height 22, radius 6, padding 3/6/3/8,
/// Callout "operator:" and value 2 apart.
///
/// - Active (5:56, query operators and corrections): accent/soft fill,
///   text/accent, then after 4 a 12 pt x in text/accent. Hover: a 1 pt
///   accent/default border inside; pressed: the border at 75 % opacity.
///   Hover on the x: a 16 pt accent/default circle, the x in text/on-accent.
/// - Neutral (5:49, filters to add): bg/inset fill, operator text/tertiary,
///   value text/primary, no x. Hover: bg/selected; pressed: bg/selected and
///   a 1 pt border/strong border.
///
/// Mouse only: neither part takes the keyboard (spec item 2).
struct FilterChipView: View {
    /// The chip.
    let chip: FilterChip
    /// A click on the body.
    let onClick: () -> Void
    /// A click on the x (Active chips).
    let onRemove: () -> Void
    /// Whether the pointer is over the chip.
    @State private var isHovered: Bool = false
    /// Whether the pointer is over the x.
    @State private var isRemoveHovered: Bool = false

    /// The body button with the x over its trailing end.
    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 2) {
                Text(chip.operatorLabel)
                    .foregroundStyle(chip.isActive ? Palette.textAccent : Palette.faintText(isSelected: isHovered))
                Text(chip.value)
                    .foregroundStyle(chip.isActive ? Palette.textAccent : Palette.textPrimary)
                if chip.isActive {
                    // The 4 gap and the x's 12 pt box; the x itself is overlaid.
                    Color.clear.frame(width: 4 + Metrics.scaled(12), height: Metrics.scaled(12))
                }
            }
            .font(Typography.callout)
            .lineLimit(1)
            .fixedSize()
            .frame(height: Metrics.scaled(16))
            .padding(.top, 3)
            .padding(.bottom, 3)
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(FilterChipStyle(isActive: chip.isActive, isHovered: isHovered))
        .focusable(false)
        .overlay(alignment: .trailing) {
            if chip.isActive {
                removeButton
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chip.operatorLabel + " " + chip.value)
    }

    /// The x: a 12 pt icon, 6 from the trailing edge; under the pointer a
    /// 16 pt accent circle behind it.
    private var removeButton: some View {
        Button(action: onRemove) {
            ZStack {
                Circle()
                    .fill(isRemoveHovered ? Palette.accent : Color.clear)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                IconView(.x, size: Metrics.scaled(12), color: isRemoveHovered ? Palette.textOnAccent : Palette.textAccent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isRemoveHovered = $0 }
        .padding(.trailing, 4)
        .accessibilityLabel("Remove " + chip.operatorLabel + " " + chip.value)
    }
}

/// The chip's fill and border for its style and state.
struct FilterChipStyle: ButtonStyle {
    /// Active (accent) or Neutral (grey).
    let isActive: Bool
    /// Whether the pointer is over the chip.
    let isHovered: Bool

    /// Draw the label on the chip's background.
    ///
    /// - Parameter configuration: The button's label and pressed state.
    /// - Returns: The chip.
    func makeBody(configuration: Configuration) -> some View {
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return configuration.label
            .background(fill(pressed: configuration.isPressed), in: shape)
            .overlay {
                if let border = border(pressed: configuration.isPressed) {
                    shape.strokeBorder(border, lineWidth: 1)
                }
            }
    }

    /// The fill.
    ///
    /// - Parameter pressed: Whether the mouse is down on it.
    /// - Returns: accent/soft for Active; bg/selected (hover, pressed) or bg/inset for Neutral.
    private func fill(pressed: Bool) -> Color {
        if isActive {
            return Palette.accentSoft
        }
        return isHovered || pressed ? Palette.selected : Palette.inset
    }

    /// The 1 pt inside border, if any.
    ///
    /// - Parameter pressed: Whether the mouse is down on it.
    /// - Returns: accent/default (75 % while pressed) for a hovered Active
    ///   chip, border/strong for a pressed Neutral one, else `nil`.
    private func border(pressed: Bool) -> Color? {
        if isActive {
            if pressed {
                return Palette.accent.opacity(0.75)
            }
            return isHovered ? Palette.accent : nil
        }
        return pressed ? Palette.borderStrong : nil
    }
}
