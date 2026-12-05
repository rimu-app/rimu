import SwiftUI

/// Consecutive setting rows (Figma "Rows", in every Settings pane): a
/// column with a small gap, 4 for the 36 and 42 pt rows and 14 for the
/// 26 pt Notifications rows, so one-line rows repeat every 40. The pane's
/// own 20 pt spacing stays around the group.
struct SettingsRows<Content: View>: View {
    /// The gap between rows.
    var spacing: CGFloat = 4
    /// The rows.
    @ViewBuilder let content: () -> Content

    /// The rows in a column.
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
    }
}

/// A Figma settings row: title (Body) over a caption (Caption, tertiary,
/// or status/danger for a problem), the toggle at right, padding 4, 16 apart
/// (10 in Remote content's tracker list row).
struct SettingsRow: View {
    /// The title.
    let title: String
    /// The caption.
    let caption: String
    /// The value.
    @Binding var isOn: Bool
    /// The caption's colour.
    var captionColor: Color = Palette.textTertiary
    /// The space between the text and the toggle.
    var spacing: CGFloat = 16

    /// Title, caption and toggle.
    var body: some View {
        HStack(spacing: spacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                Text(caption)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(captionColor)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RimuToggle(isOn: $isOn, label: title)
        }
        .padding(.vertical, 4)
    }
}
