import SwiftUI

/// The mark a row in a multiple selection shows in place of its avatar
/// (Figma "Several selected, proposed", frame "Check"): a circle filled with
/// accent/default (radius half the size) and the 16 pt check icon in
/// text/on-accent, centred. Both grow with the text size, as the avatar does.
struct SelectionCheck: View {
    /// The circle's diameter (32 at the default text size).
    let size: CGFloat

    /// The circle and its check.
    var body: some View {
        Circle()
            .fill(Palette.accent)
            .frame(width: size, height: size)
            .overlay {
                IconView(.check, size: size / 2, color: Palette.textOnAccent)
                    .frame(width: size / 2, height: size / 2)
            }
            .accessibilityHidden(true)
    }
}
