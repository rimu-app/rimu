import SwiftUI

/// The Figma "Label chip" (in "Reading view, labels" 332:41051): a label's
/// name in Caption, text/secondary, on bg/inset; padding 1/6, radius 4.
struct LabelChip: View {
    /// The label's name ("Clients / Acme").
    let title: String

    /// The chip.
    var body: some View {
        Text(title)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)
            .padding(.vertical, 1)
            .padding(.horizontal, 6)
            .background(Palette.inset, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .accessibilityLabel("Label \(title)")
    }
}
