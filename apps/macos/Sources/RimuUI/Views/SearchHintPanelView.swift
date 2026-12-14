import SwiftUI

/// The search hint panel (Figma "Search hints" in 156:17971, 156:18540 and
/// 156:19008): directly under the focused search field, as wide as it;
/// radius 10, bg/elevated, a 1 pt border/subtle, the Popover shadow, padding
/// 6. An optional header (Section style, text/tertiary, padding 6/0/4/10),
/// the rows, then the footer hints (keycap and Caption, padding 8/0/4/10, 14 apart).
struct SearchHintPanelView: View {
    /// The main window model.
    let model: AppModel
    /// The list shown.
    let list: SearchHintList

    /// The panel.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header = list.header {
                Text(header)
                    .font(Typography.section)
                    .tracking(Typography.sectionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .padding(.leading, 10)
            }
            ForEach(Array(list.rows.enumerated()), id: \.element.id) { index, row in
                SearchHintRowView(row: row, isSelected: model.searchHints.selected == index) {
                    model.chooseSearchHint(index)
                }
            }
            footer
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One layer, so the shadow falls around the card only, not around each chip.
        .compositingGroup()
        .popoverShadow()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search hints")
    }

    /// The keyboard hints for the list's mode.
    private var footer: some View {
        HStack(spacing: 14) {
            switch list.mode {
            case .operators:
                hint("↑↓", "select")
                hint("Enter", "insert")
                hint("esc", "close")
            case .values:
                hint("↑↓", "select")
                hint("Enter", "complete")
                hint("esc", "close")
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
        .padding(.leading, 10)
    }

    /// One keycap with its label.
    ///
    /// - Parameters:
    ///   - key: The keycap text.
    ///   - label: What the key does.
    /// - Returns: The hint.
    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Keycap(text: key)
            Text(label)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
    }
}
