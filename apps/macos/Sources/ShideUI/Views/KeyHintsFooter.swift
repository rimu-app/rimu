import SwiftUI

/// The Figma "Keyboard hints" under search results (10:352): fixed under
/// the list in every sort order, a 1 pt border/subtle on top, padding 10
/// top, 12 bottom, 14 left; items 12 apart, each a keycap and a Caption in
/// text/tertiary, 5 apart. Not shown when there are no results.
struct KeyHintsFooter: View {
    /// The items: key caps and what they do.
    static let items: [(key: String, label: String)] = [
        ("↑↓", "select"), ("Enter", "open"), ("⌘ Enter", "open in tab"), ("esc", "clear"),
    ]

    /// The row of hints.
    var body: some View {
        HStack(spacing: 12) {
            ForEach(Self.items, id: \.key) { item in
                HStack(spacing: 5) {
                    Keycap(text: item.key)
                    Text(item.label)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
        .padding(.leading, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
}
