import SwiftUI

/// A Figma settings row: title (Body) over a caption (Caption, tertiary),
/// the toggle at right, padding 4, 16 apart.
struct SettingsRow: View {
    /// The title.
    let title: String
    /// The caption.
    let caption: String
    /// The value.
    @Binding var isOn: Bool

    /// Title, caption and toggle.
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                Text(caption)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ShideToggle(isOn: $isOn, label: title)
        }
        .padding(.vertical, 4)
    }
}
