import SwiftUI

/// A heading of search results (Figma "Group Best matches", "Group Similar
/// in meaning" in 10:352, and the date groups of 218:30902): 30 high, full
/// width, padding 10 top, 6 bottom, 14 at the sides, Section style in
/// text/tertiary, no count, no line.
struct SearchGroupHeader: View {
    /// "Best matches", "Similar in meaning", "Today", a month…
    let title: String

    /// The heading.
    var body: some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
            .padding(.top, 10)
            .padding(.bottom, 6)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
