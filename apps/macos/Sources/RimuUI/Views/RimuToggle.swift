import SwiftUI

/// The Figma "Toggle": 28×16, radius 8, accent/default when on and
/// border/strong when off, a 12 pt knob: white when off, text/on-accent when
/// on (white in most themes; dark where the accent is light, as in Mono Dark,
/// so the knob stays visible).
struct RimuToggle: View {
    /// The value.
    @Binding var isOn: Bool
    /// The accessible label.
    let label: String

    /// The switch.
    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.12)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Palette.accent : Palette.borderStrong)
                    .frame(width: 28, height: 16)
                Circle()
                    .fill(isOn ? Palette.textOnAccent : Color.white)
                    .frame(width: 12, height: 12)
                    .padding(2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}
