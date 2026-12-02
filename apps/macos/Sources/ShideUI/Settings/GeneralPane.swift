import SwiftUI

/// The General pane (Figma 241:36549): rows 36 high, 20 apart like every
/// panel child. For now one row, "Show mail in Spotlight".
struct GeneralPane: View {
    /// The window model (the preference and the Spotlight feed).
    let model: AppModel

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.general.title) {
            GeneralRow(title: "Show mail in Spotlight") {
                ShideToggle(
                    isOn: Binding(
                        get: { model.general.showsMailInSpotlight },
                        set: { model.setShowsMailInSpotlight($0) }
                    ), label: "Show mail in Spotlight")
            }
        }
    }
}

/// A General row (Figma 241:36616): 36 high, the label (Body, text/primary)
/// filling the left, 16 before the control at the right, both centred.
struct GeneralRow<Control: View>: View {
    /// The label.
    let title: String
    /// The control at the right.
    @ViewBuilder let control: () -> Control

    /// Label and control.
    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 18)
            control()
        }
        .frame(height: 36)
    }
}
