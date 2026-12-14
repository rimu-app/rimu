import SwiftUI

/// The two rows that end the General pane (Figma 474:56079, 474:56084):
/// "Update automatically" with its switch, then the version and the last
/// check ("Rimu 1.0 (160) · Last checked today at 14:05") with the "Check
/// for Updates" button. Both controls are disabled where the app cannot
/// update itself.
struct UpdateRows: View {
    /// The updates model.
    let updates: UpdatesModel

    /// The two rows.
    var body: some View {
        GeneralRow(title: "Update automatically") {
            RimuToggle(
                isOn: Binding(
                    get: { updates.updatesAutomatically },
                    set: { updates.setUpdatesAutomatically($0) }
                ), label: "Update automatically"
            )
            .disabled(!updates.isAvailable)
        }
        GeneralRow(title: updates.versionLine()) {
            SettingsButton(title: "Check for Updates") { updates.check() }
                .disabled(!updates.canCheck)
        }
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
