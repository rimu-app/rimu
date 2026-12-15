import SwiftUI

/// Consecutive setting rows (Figma "Rows", in every Settings pane): a
/// column with a small gap: 4 for the 36 and 42 pt rows, 8 for the Reading
/// form and 14 for the 26 pt Notifications rows. The pane's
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

/// A Figma settings row (Appearance, Remote content): the checkbox at the
/// left edge, 10 before the title (Body) over a caption (Caption, tertiary,
/// or status/danger for a problem) 2 apart; the box is level with the
/// title; padding 4. A click on the title or the caption changes the value
/// too.
struct SettingsRow: View {
    /// The title.
    let title: String
    /// The caption.
    let caption: String
    /// The value.
    @Binding var isOn: Bool
    /// The caption's colour.
    var captionColor: Color = Palette.textTertiary

    /// Checkbox, title and caption.
    var body: some View {
        RimuCheckbox(isOn: $isOn, label: title, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                CheckboxTitle(text: title)
                Text(caption)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(captionColor)
                    .frame(minHeight: Metrics.scaled(14))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}
