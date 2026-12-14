import SwiftUI

/// The Figma "Kbd" keycap: Medium 11 text/secondary on bg/surface, radius 4,
/// border/strong outline with a slightly heavier bottom edge.
struct Keycap: View {
    /// The key text ("r", "/", "⌘↩").
    let text: String

    /// The text in the keycap.
    var body: some View {
        Text(text)
            .font(Typography.captionMedium)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 5)
            .padding(.top, 1)
            .padding(.bottom, 1.5)
            .frame(minWidth: Metrics.scaled(18), minHeight: Metrics.scaled(18.5))
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Palette.borderStrong, lineWidth: 1)
            )
            .overlay(alignment: .bottom) {
                // The heavier bottom edge (1.5 in Figma).
                Rectangle().fill(Palette.borderStrong).frame(height: 0.5).padding(.horizontal, 3)
            }
            .accessibilityHidden(true)
    }
}
