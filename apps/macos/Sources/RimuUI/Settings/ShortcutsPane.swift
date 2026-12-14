import SwiftUI

/// The Shortcuts pane (Figma 383:45538): the Preset control (Gmail, Apple
/// Mail, Outlook), then the chosen preset's shortcut table, built from
/// `ShortcutTable` (the app's real keys).
struct ShortcutsPane: View {
    /// The window model (the shortcut preset).
    let model: AppModel

    /// The control and the table.
    var body: some View {
        let preset: KeymapPreset = model.keymap.preset
        SettingsPanel(title: SettingsPane.shortcuts.title) {
            // Figma: the label above the control, 8 apart.
            VStack(alignment: .leading, spacing: 8) {
                Text("Preset")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                SegmentPicker(options: KeymapPreset.allCases, selection: preset, title: \.title) { chosen in
                    model.keymap.preset = chosen
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ShortcutTable.groups(for: preset), id: \.title) { group in
                    Text(group.title)
                        .font(Typography.section)
                        .tracking(Typography.sectionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: Metrics.scaled(14))
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                    ForEach(group.rows, id: \.label) { row in
                        ShortcutRowView(row: row)
                    }
                }
            }
        }
    }
}

/// A shortcut row: 31.5 high, padding 6 vertically, 6 apart, a 1 pt bottom
/// border/subtle; the label (Body, text/primary) and one key cap per key.
struct ShortcutRowView: View {
    /// The row.
    let row: ShortcutRow

    /// Label and keys.
    var body: some View {
        HStack(spacing: 6) {
            Text(row.label)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            ForEach(row.keys, id: \.self) { key in
                Keycap(text: key)
            }
        }
        .padding(.vertical, 6)
        .padding(.bottom, 1)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}
