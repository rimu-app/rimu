import CoreGraphics

/// How the filter bar fits its width (spec item 7).
public struct FilterBarFit: Equatable, Sendable {
    /// How many grey chips are shown, from the start of their fixed order.
    public let suggestionCount: Int
    /// Whether the query chips scroll horizontally (then no grey chip is shown).
    public let scrollsQuery: Bool
}

/// The filter bar's one-line overflow rule: grey chips drop from the end
/// first; when the query chips alone still do not fit, they scroll,
/// clipped 10 before Sort. Sort never moves; there is no "+N".
public enum FilterBarLayout {
    /// Space between chips (Figma "Filter bar" gap).
    public static let gap: CGFloat = 6
    /// The divider between the groups (1×16 border/subtle).
    public static let dividerWidth: CGFloat = 1
    /// Least space before Sort when nothing scrolls: the gap on both sides of the spacer.
    public static let sortGap: CGFloat = 12
    /// Space between the scrolling chips and Sort (Figma "Narrow window").
    public static let scrollSortGap: CGFloat = 10

    /// Decide what shows.
    ///
    /// - Parameters:
    ///   - available: The bar's width inside its 16 side padding.
    ///   - queryWidths: Each query chip's width, in order.
    ///   - suggestionWidths: Each grey chip's width, in order.
    ///   - sortWidth: The Sort chip's width.
    /// - Returns: The most grey chips that fit with every query chip, or
    ///   scrolling query chips when even those do not fit.
    public static func fit(available: CGFloat, queryWidths: [CGFloat], suggestionWidths: [CGFloat], sortWidth: CGFloat) -> FilterBarFit {
        let query: CGFloat = row(queryWidths)
        for count in stride(from: suggestionWidths.count, through: 0, by: -1) {
            var needed: CGFloat = query + sortGap + sortWidth
            if count > 0 {
                needed += row(Array(suggestionWidths.prefix(count)))
                needed += showsDivider(queryCount: queryWidths.count, suggestionCount: count) ? gap + dividerWidth + gap : 0
            }
            if needed <= available {
                return FilterBarFit(suggestionCount: count, scrollsQuery: false)
            }
        }
        return FilterBarFit(suggestionCount: 0, scrollsQuery: true)
    }

    /// The width of the scrolling query chips.
    ///
    /// - Parameters:
    ///   - available: The bar's width inside its padding.
    ///   - sortWidth: The Sort chip's width.
    /// - Returns: The width left of Sort, 10 before it.
    public static func scrollWidth(available: CGFloat, sortWidth: CGFloat) -> CGFloat {
        max(0, available - sortWidth - scrollSortGap)
    }

    /// Whether the divider shows: only between two non-empty groups.
    ///
    /// - Parameters:
    ///   - queryCount: Query chips shown.
    ///   - suggestionCount: Grey chips shown.
    /// - Returns: `true` when both groups have chips.
    public static func showsDivider(queryCount: Int, suggestionCount: Int) -> Bool {
        queryCount > 0 && suggestionCount > 0
    }

    /// The width of chips in a row, `gap` apart.
    ///
    /// - Parameter widths: The chips' widths.
    /// - Returns: The total, 0 for none.
    private static func row(_ widths: [CGFloat]) -> CGFloat {
        widths.isEmpty ? 0 : widths.reduce(0, +) + gap * CGFloat(widths.count - 1)
    }
}
