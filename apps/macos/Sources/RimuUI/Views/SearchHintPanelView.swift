import SwiftUI

/// The search hint panel (Figma "Search hints" in 662:96739, 156:18540 and
/// 156:19008): directly under the focused search field, as wide as it;
/// radius 10, bg/elevated, a 1 pt border/subtle, the Popover shadow, padding
/// 6. An optional header (Section style, text/tertiary, padding 6/0/4/10),
/// the rows, then the footer hints (keycap and Caption, padding 8/0/4/10, 14 apart).
struct SearchHintPanelView: View {
    /// The main window model.
    let model: AppModel
    /// The list shown.
    let list: SearchHintList
    /// The height of the window, which the panel stays inside.
    @Environment(\.mainWindowHeight) private var windowHeight: CGFloat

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
            SearchHintRowsView(model: model, rows: list.rows, maxHeight: rowsLimit)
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

    /// The height the window leaves for the rows: without the toolbar down to
    /// the panel (48), the panel's padding, header (24) and footer (31), and
    /// 10 under it.
    private var rowsLimit: CGFloat {
        let header: CGFloat = list.header == nil ? 0 : Metrics.scaled(14) + 10
        return max(Metrics.scaled(32), windowHeight - Metrics.scaled(48) - 12 - header - Metrics.scaled(18.5) - 12 - 10)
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
