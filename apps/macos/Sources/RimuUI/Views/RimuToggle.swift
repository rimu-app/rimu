import SwiftUI

/// The Figma "Toggle": 28×16, radius 8, accent/default when on and
/// border/strong when off, a 12 pt knob: white when off, toggle/knob-on when
/// on (white in every light set, bg/window in every dark set, where accents
/// are light and a white knob can vanish).
struct RimuToggle: View {
    /// The value.
    @Binding var isOn: Bool
    /// The accessible label.
    let label: String
    /// Whether the system asks for less motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool

    /// The switch.
    var body: some View {
        Button {
            withAnimation(Motion.animation(.easeOut(duration: 0.12), reduce: reduceMotion)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Palette.accent : Palette.borderStrong)
                    .frame(width: 28, height: 16)
                Circle()
                    .fill(Self.knob(isOn: isOn).map(Palette.color) ?? Color.white)
                    .frame(width: 12, height: 12)
                    .padding(2)
            }
            // A 36×24 target; the layout frame stays 28×16.
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }

    /// The knob's palette colour.
    ///
    /// - Parameter isOn: Whether the switch is on.
    /// - Returns: `.toggleKnobOn` for a switched-on knob; `nil` for the
    ///   white knob of a switched-off one.
    static func knob(isOn: Bool) -> PaletteColor? {
        isOn ? .toggleKnobOn : nil
    }
}
