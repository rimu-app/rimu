import SwiftUI

/// The two "Updates:" rows of the General pane (Figma "Settings · General,
/// form with one control edge"): "Updates:" with the checkbox "Update
/// automatically", then, under it and without a label, the version and
/// the last check ("Rimu 1.0 (160) · Last checked today at 14:05") with
/// the "Check for Updates" button 12 after it (under it at the text sizes
/// where the two do not fit side by side). Both controls are disabled where
/// the app cannot update itself.
struct UpdateRows: View {
    /// The updates model.
    let updates: UpdatesModel

    /// The two rows.
    var body: some View {
        FormRow(title: "Updates", controlHeight: CheckboxLook.lineHeight) {
            RimuCheckbox(
                "Update automatically",
                isOn: Binding(
                    get: { updates.updatesAutomatically },
                    set: { updates.setUpdatesAutomatically($0) }
                )
            )
            .disabled(!updates.isAvailable)
        }
        FormRow(title: "") {
            // At the larger text sizes the line and the button do not fit
            // side by side; the button then goes under the line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    versionLine
                    checkButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    versionLine
                        .frame(height: Metrics.scaled(30))
                    checkButton
                }
            }
        }
    }

    /// The version and the last check (Body, text/primary).
    private var versionLine: some View {
        Text(updates.versionLine())
            .font(Typography.body)
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .frame(height: Metrics.scaled(18))
    }

    /// "Check for Updates".
    private var checkButton: some View {
        SettingsButton(title: "Check for Updates") { updates.check() }
            .disabled(!updates.canCheck)
    }
}

/// A button in a settings row (Figma 474:56087): 30 high with its 1 pt
/// border/control, radius 6, bg/surface, padding 10 left and 8 right inside
/// the border, the title in Body, text/primary. A pop-up button without
/// the chevron.
struct SettingsButton: View {
    /// The title.
    let title: String
    /// What a click does.
    let action: () -> Void

    /// The button.
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
                .padding(.leading, 11)
                .padding(.trailing, 9)
                .frame(height: Metrics.scaled(30))
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
