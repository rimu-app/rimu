import SwiftUI

/// The Reading pane (Figma "Settings · Reading", 466:54718): rows 4 apart
/// (`SettingsRows`). "Email font" with its caption and a pop-up (System,
/// New York, the installed families; menu Figma 466:54887, 8 under the
/// button, eight rows then it scrolls), "Text size" with a pop-up of the
/// sizes, and the "Simplify emails" switch with its caption. Every change
/// applies at once.
struct ReadingPane: View {
    /// The window model (the reading preferences, the open menu).
    let model: AppModel

    /// The pane, with the open menu over it.
    var body: some View {
        @Bindable var reading: ReadingSettings = model.reading
        SettingsPanel(title: SettingsPane.reading.title) {
            SettingsRows {
                ReadingRow(title: "Email font", caption: "For emails that don't choose their own font") {
                    PopUpButton(
                        title: reading.fontTitle, dotIndex: nil, isOpen: isOpen(.emailFont),
                        accessibilityName: GeneralMenu.emailFont.accessibilityName
                    ) {
                        model.toggleGeneralMenu(.emailFont)
                    }
                }
                .popUpMenuAnchor(.emailFont)
                GeneralRow(title: "Text size") {
                    PopUpButton(
                        title: "\(reading.textSize)", dotIndex: nil, isOpen: isOpen(.textSize),
                        accessibilityName: GeneralMenu.textSize.accessibilityName
                    ) {
                        model.toggleGeneralMenu(.textSize)
                    }
                }
                .popUpMenuAnchor(.textSize)
                SettingsRow(
                    title: "Simplify emails",
                    caption: "Show every email in your font and colors, without the sender's layout",
                    isOn: $reading.simplifiesEmails)
            }
        }
        .popUpMenuHost(model)
    }

    /// Whether a menu is the open one.
    ///
    /// - Parameter menu: The menu.
    /// - Returns: `true` while it is open.
    private func isOpen(_ menu: GeneralMenu) -> Bool {
        model.settings.generalMenu?.menu == menu
    }
}

/// A Reading row with a caption (Figma "Email font", 42 high): padding 4
/// above and below, the label (Body, text/primary) over its caption
/// (Caption, text/tertiary) 2 apart filling the left, 16 before the control
/// at the right, both centred.
struct ReadingRow<Control: View>: View {
    /// The label.
    let title: String
    /// The caption under the label.
    let caption: String
    /// The control at the right.
    @ViewBuilder let control: () -> Control

    /// Label, caption and control.
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                Text(caption)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(14))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.vertical, 4)
    }
}
