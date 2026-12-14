import SwiftUI

/// The button of a reader popover (Figma "31 · Unsubscribe", "After
/// pressing"): Body, 30 high, radius 6, padding 5/8/5/10 inside a 1 pt
/// border; bg/surface with text/primary, bg/hover under the pointer,
/// bg/selected while held down, and bg/inset with text/tertiary while it is
/// busy, when it does nothing.
struct PopoverButton: View {
    /// The title.
    let title: String
    /// Whether the button's work is running: it is greyed out and does nothing.
    var isBusy: Bool = false
    /// What a click does.
    let action: @MainActor () -> Void

    /// The button.
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.body)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
                .padding(.leading, 11)
                .padding(.trailing, 9)
                .frame(height: Metrics.scaled(30))
        }
        .buttonStyle(PopoverButtonStyle(isBusy: isBusy))
        .disabled(isBusy)
    }
}

/// The look of a `PopoverButton` in its states.
struct PopoverButtonStyle: ButtonStyle {
    /// A state of the button.
    enum Look: Equatable {
        /// At rest.
        case resting
        /// Under the pointer.
        case hovered
        /// Held down.
        case pressed
        /// Busy: greyed out.
        case busy
    }

    /// A look to draw whatever the pointer does, for development snapshots; `nil` otherwise.
    @MainActor static var snapshotLook: Look?

    /// Whether the button's work is running.
    let isBusy: Bool

    /// The button.
    ///
    /// - Parameter configuration: The label and pressed state.
    /// - Returns: The styled button.
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            let look: Look = Self.snapshotLook ?? Self.look(isBusy: isBusy, hovering: hovering, pressed: configuration.isPressed)
            configuration.label
                .foregroundStyle(Self.text(for: look))
                .background(Self.fill(for: look), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
                .contentShape(Rectangle())
        }
    }

    /// The look for what is happening to the button.
    ///
    /// - Parameters:
    ///   - isBusy: Whether its work is running.
    ///   - hovering: Whether the pointer is over it.
    ///   - pressed: Whether it is held down.
    /// - Returns: `busy` first, then `pressed`, then `hovered`, else `resting`.
    static func look(isBusy: Bool, hovering: Bool, pressed: Bool) -> Look {
        if isBusy {
            return .busy
        }
        if pressed {
            return .pressed
        }
        return hovering ? .hovered : .resting
    }

    /// The fill of a look.
    ///
    /// - Parameter look: The look.
    /// - Returns: bg/surface, bg/hover, bg/selected or bg/inset.
    static func fill(for look: Look) -> Color {
        switch look {
        case .resting:
            return Palette.surface
        case .hovered:
            return Palette.hover
        case .pressed:
            return Palette.selected
        case .busy:
            return Palette.inset
        }
    }

    /// The title's colour in a look.
    ///
    /// - Parameter look: The look.
    /// - Returns: text/tertiary while busy, else text/primary.
    static func text(for look: Look) -> Color {
        switch look {
        case .resting, .hovered, .pressed:
            return Palette.textPrimary
        case .busy:
            return Palette.textTertiary
        }
    }
}
