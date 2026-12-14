import SwiftUI

/// The Figma "Button" component: radius 6, padding 5/12, 8 pt gap, a Body
/// Medium label and an optional shortcut (Caption).
///
/// Kinds: Primary (accent/button fill, status/danger for a destructive one,
/// label and shortcut text/on-accent),
/// Secondary (bg/surface with a border/control outline, text/primary, the
/// shortcut at 70%) and Ghost (no fill, label and shortcut text/secondary;
/// a selected Ghost, such as the Preview toggle when on, takes bg/selected
/// and a text/primary label). Disabled (Figma State=Disabled): a Secondary
/// or Ghost button keeps its colours at 45% opacity; a Primary button is
/// drawn solid in bg/inset with a text/tertiary label and a 1 pt
/// border/control outline (237:32158), since dimming it would leave a
/// text/on-accent label on a pale accent fill. Disabled buttons do not
/// change on hover or press. With Increase Contrast on, every kind has a
/// 1 pt text/primary outline drawn inside (Figma "With Increase Contrast on").
struct RimuButton: View {
    /// The Figma button kinds.
    enum Kind {
        /// The main action of a window.
        case primary
        /// A bordered secondary action.
        case secondary
        /// A quiet action without a fill.
        case ghost
    }

    /// The colours of a kind in a state (hover aside).
    struct Style: Equatable {
        /// The fill.
        let fill: Color
        /// The label colour.
        let label: Color
        /// The shortcut colour.
        let shortcut: Color
        /// The shortcut's opacity.
        let shortcutOpacity: Double
        /// The opacity of the whole button (below 1 for a dimmed disabled button).
        let opacity: Double
        /// Whether the button has the 1 pt inside border/control outline:
        /// Secondary always, and a disabled Primary (Figma 237:32158), whose
        /// bg/inset fill has no visible edge on a dark dialog otherwise; every
        /// kind with Increase Contrast on.
        let hasBorder: Bool
        /// The outline's colour: border/control, or text/primary with Increase Contrast on.
        let border: PaletteColor

        /// The colours of a kind.
        ///
        /// - Parameters:
        ///   - kind: The kind.
        ///   - isSelected: Whether a toggle button is on (Ghost only; other kinds ignore it).
        ///   - isDestructive: Whether a Ghost or Secondary label is status/danger
        ///     ("Remove account…", the dialog's "Remove"), or a Primary fill
        ///     is status/danger (the folder delete confirmation's "Delete").
        ///   - isEnabled: Whether the button can be pressed.
        ///   - increasedContrast: Whether Increase Contrast is on: every kind
        ///     then has the outline, in text/primary.
        init(kind: Kind, isSelected: Bool, isDestructive: Bool = false, isEnabled: Bool = true, increasedContrast: Bool = false) {
            border = increasedContrast ? .textPrimary : .borderControl
            switch kind {
            case .primary:
                fill = isEnabled ? (isDestructive ? Palette.danger : Palette.accentButton) : Palette.inset
                label = isEnabled ? Palette.textOnAccent : Palette.textTertiary
                shortcut = isEnabled ? Palette.textOnAccent : Palette.textTertiary
                shortcutOpacity = 1
                opacity = 1
                hasBorder = !isEnabled || increasedContrast
            case .secondary:
                fill = Palette.surface
                label = isDestructive ? Palette.danger : Palette.textPrimary
                shortcut = Palette.textPrimary
                shortcutOpacity = 0.7
                opacity = isEnabled ? 1 : 0.45
                hasBorder = true
            case .ghost:
                fill = isSelected ? Palette.selected : Color.clear
                if isDestructive {
                    label = Palette.danger
                } else {
                    label = isSelected ? Palette.textPrimary : Palette.textSecondary
                }
                shortcut = Palette.textSecondary
                shortcutOpacity = 1
                opacity = isEnabled ? 1 : 0.45
                hasBorder = increasedContrast
            }
        }
    }

    /// The label.
    let title: String
    /// The shortcut hint ("⌘ Enter"), if any.
    var shortcut: String?
    /// The kind.
    let kind: Kind
    /// Whether a toggle button is on (the Ghost Preview button while the preview shows).
    var isSelected: Bool = false
    /// Whether a Ghost or Secondary button's label is status/danger, or a Primary button's fill.
    var isDestructive: Bool = false
    /// Whether the button fills the width it is given (the onboarding provider buttons).
    var stretches: Bool = false
    /// What the button does.
    let action: () -> Void

    /// Whether the button is enabled.
    @Environment(\.isEnabled) private var isEnabled: Bool
    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false

    /// The label, shortcut and kind styling.
    var body: some View {
        let style: Style = Style(
            kind: kind, isSelected: isSelected, isDestructive: isDestructive, isEnabled: isEnabled,
            increasedContrast: DisplayContrast.shared.isIncreased)
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(style.label)
                    .frame(height: Metrics.scaled(18))
                if let shortcut {
                    Text(shortcut)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(style.shortcut)
                        .opacity(style.shortcutOpacity)
                }
            }
            .frame(maxWidth: stretches ? .infinity : nil)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(fill(style), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if style.hasBorder {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.color(style.border), lineWidth: 1)
                }
            }
            .opacity(style.opacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(UndimmedButtonStyle())
        .onHover { hovering = $0 }
    }

    /// The fill, with bg/hover under the pointer for the quieter kinds
    /// (a selected Ghost keeps bg/selected).
    ///
    /// - Parameter style: The kind's colours.
    /// - Returns: The fill.
    private func fill(_ style: Style) -> Color {
        switch kind {
        case .primary:
            return style.fill
        case .secondary:
            return hovering && isEnabled ? Palette.hover : style.fill
        case .ghost:
            return hovering && isEnabled && !isSelected ? Palette.hover : style.fill
        }
    }
}

/// A button style that draws the label as given, in every state. The
/// system's plain style also fades a disabled button, on top of the
/// button's own disabled colours, which made a disabled Primary button
/// nearly invisible; `RimuButton` decides its disabled look itself.
struct UndimmedButtonStyle: ButtonStyle {
    /// The label, unchanged.
    ///
    /// - Parameter configuration: The button's label and state.
    /// - Returns: The label.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
