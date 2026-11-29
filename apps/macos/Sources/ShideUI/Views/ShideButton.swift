import SwiftUI

/// The Figma "Button" component: radius 6, padding 5/12, 8 pt gap, a Body
/// Medium label and an optional shortcut (Caption).
///
/// Kinds: Primary (accent/default fill, label and shortcut text/on-accent),
/// Secondary (bg/surface with a border/strong outline, text/primary, the
/// shortcut at 70%) and Ghost (no fill, label and shortcut text/secondary;
/// a selected Ghost, such as the Preview toggle when on, takes bg/selected
/// and a text/primary label). Figma has no disabled variant; disabled
/// buttons keep their kind's colours at 45% opacity so text stays crisp.
struct ShideButton: View {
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

        /// The colours of a kind.
        ///
        /// - Parameters:
        ///   - kind: The kind.
        ///   - isSelected: Whether a toggle button is on (Ghost only; other kinds ignore it).
        ///   - isDestructive: Whether a Ghost or Secondary label is status/danger
        ///     ("Remove account…", the dialog's "Remove"; Primary ignores it).
        init(kind: Kind, isSelected: Bool, isDestructive: Bool = false) {
            switch kind {
            case .primary:
                fill = Palette.accent
                label = Palette.textOnAccent
                shortcut = Palette.textOnAccent
                shortcutOpacity = 1
            case .secondary:
                fill = Palette.surface
                label = isDestructive ? Palette.danger : Palette.textPrimary
                shortcut = Palette.textPrimary
                shortcutOpacity = 0.7
            case .ghost:
                fill = isSelected ? Palette.selected : Color.clear
                if isDestructive {
                    label = Palette.danger
                } else {
                    label = isSelected ? Palette.textPrimary : Palette.textSecondary
                }
                shortcut = Palette.textSecondary
                shortcutOpacity = 1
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
    /// Whether a Ghost or Secondary button's label is status/danger.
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
        let style: Style = Style(kind: kind, isSelected: isSelected, isDestructive: isDestructive)
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(style.label)
                    .frame(height: 18)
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
                switch kind {
                case .secondary:
                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1)
                case .primary, .ghost:
                    EmptyView()
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
