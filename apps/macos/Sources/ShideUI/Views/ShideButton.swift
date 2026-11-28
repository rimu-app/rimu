import SwiftUI

/// The Figma "Button" component: radius 6, padding 5/12, 8 pt gap, a Body
/// Medium label and an optional shortcut (Caption at 70% opacity).
///
/// Kinds: Primary (accent/default fill, text/on-accent), Secondary
/// (bg/surface with a border/strong outline, text/primary) and Ghost (no fill,
/// text/secondary). Figma has no disabled variant; disabled buttons keep their
/// kind's colours at 45% opacity so text stays crisp rather than washed out.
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

    /// The label.
    let title: String
    /// The shortcut hint ("⌘ Enter"), if any.
    var shortcut: String?
    /// The kind.
    let kind: Kind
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
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(Typography.bodyMedium)
                    .frame(height: 18)
                if let shortcut {
                    Text(shortcut)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .opacity(0.7)
                }
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: stretches ? .infinity : nil)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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

    /// The text colour of the kind.
    private var foreground: Color {
        switch kind {
        case .primary:
            return Palette.textOnAccent
        case .secondary:
            return Palette.textPrimary
        case .ghost:
            return Palette.textSecondary
        }
    }

    /// The fill of the kind (with hover for the quieter kinds).
    private var fill: Color {
        switch kind {
        case .primary:
            return Palette.accent
        case .secondary:
            return hovering && isEnabled ? Palette.hover : Palette.surface
        case .ghost:
            return hovering && isEnabled ? Palette.hover : Color.clear
        }
    }
}
