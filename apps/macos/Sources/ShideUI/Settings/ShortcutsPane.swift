import SwiftUI

/// The Shortcuts pane (Figma 16:1731): the preset control with its caption,
/// then the shortcut table, built from `ShortcutTable` (the app's real keys).
struct ShortcutsPane: View {
    /// Preset and table.
    var body: some View {
        SettingsPanel(title: SettingsPane.shortcuts.title) {
            HStack(spacing: 10) {
                preset
                Text("Custom keymaps, Vim and Apple Mail presets come later.")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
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

    /// The preset control: 30 high, padding 5/8/5/10, 6 apart, radius 6, a
    /// 1 pt border/strong. There is one preset, so it opens nothing.
    private var preset: some View {
        HStack(spacing: 6) {
            Text("Preset: Gmail (default)")
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .frame(height: 18)
            IconView(.chevronDown, size: 14)
                .frame(width: 14, height: 14)
        }
        .padding(.top, 5)
        .padding(.trailing, 8)
        .padding(.bottom, 5)
        .padding(.leading, 10)
        .frame(height: 30)
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1))
    }
}

/// A shortcut row: 32 high, padding 6 vertically, 6 apart, a 1 pt bottom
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
            ForEach(Array(row.keys.enumerated()), id: \.offset) { _, key in
                switch key {
                case .key(let text):
                    Keycap(text: text)
                case .ellipsis:
                    Text("…")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(height: 32)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}
