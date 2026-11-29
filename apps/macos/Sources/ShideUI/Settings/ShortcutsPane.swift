import SwiftUI

/// The Shortcuts pane (Figma 16:1731): the shortcut table, built from
/// `ShortcutTable` (the app's real keys).
struct ShortcutsPane: View {
    /// The table.
    var body: some View {
        SettingsPanel(title: SettingsPane.shortcuts.title) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ShortcutTable.groups, id: \.title) { group in
                    Text(group.title)
                        .font(Typography.section)
                        .tracking(Typography.sectionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: 14)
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
                .frame(height: 18)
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
