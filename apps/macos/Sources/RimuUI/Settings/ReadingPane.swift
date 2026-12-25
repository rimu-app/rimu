import SwiftUI

/// The Reading pane (Figma "Settings · Reading, form with one control
/// edge"): a form (`FormRow`), rows 8 apart. "Email font:" with a pop-up
/// (System, New York, the installed families; eight rows then its menu
/// scrolls) and its caption 4 under the pop-up, "Email text size:" with a pop-up
/// of the sizes, and "Layout:" with the checkbox "Simplify emails", its
/// caption 4 under the title and starting where the title does. Every
/// change applies at once.
struct ReadingPane: View {
    /// The window model (the reading preferences, the open menu).
    let model: AppModel

    /// The pane, with the open menu over it.
    var body: some View {
        @Bindable var reading: ReadingSettings = model.reading
        SettingsPanel(title: SettingsPane.reading.title) {
            SettingsRows(spacing: 8) {
                FormRow(title: "Email font", style: .padded) {
                    VStack(alignment: .leading, spacing: 4) {
                        PopUpButton(
                            title: reading.fontTitle, dotIndex: nil, isOpen: isOpen(.emailFont),
                            accessibilityName: GeneralMenu.emailFont.accessibilityName
                        ) {
                            model.toggleGeneralMenu(.emailFont)
                        }
                        .popUpMenuAnchor(.emailFont)
                        FormCaption(text: "For emails that don't choose their own font")
                    }
                }
                FormRow(title: "Email text size", style: .padded) {
                    PopUpButton(
                        title: "\(reading.textSize)", dotIndex: nil, isOpen: isOpen(.textSize),
                        accessibilityName: GeneralMenu.textSize.accessibilityName
                    ) {
                        model.toggleGeneralMenu(.textSize)
                    }
                    .popUpMenuAnchor(.textSize)
                }
                FormRow(title: "Layout", controlHeight: CheckboxLook.lineHeight, style: .padded) {
                    VStack(alignment: .leading, spacing: 4) {
                        RimuCheckbox("Simplify emails", isOn: $reading.simplifiesEmails)
                        FormCaption(text: "Show every email in your font and colors, without the sender's layout")
                            .padding(.leading, CheckboxLook.titleInset)
                    }
                }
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

/// A caption under a form row's control: Caption, text/tertiary, 14 high on
/// one line; it wraps, and its row grows, where one line cannot hold it.
struct FormCaption: View {
    /// The caption.
    let text: String

    /// The caption.
    var body: some View {
        Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textTertiary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: Metrics.scaled(14))
    }
}
