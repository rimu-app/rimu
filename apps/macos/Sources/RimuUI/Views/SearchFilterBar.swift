import SwiftUI

/// The search results' filter bar (Figma "Filter bar" in 10:352): across
/// the list and the reading pane under the toolbar, bg/window, padding
/// 10/16, gap 6, a 1 pt border/subtle at the bottom. On the left the chips
/// of the query (operators, then corrected words), a 1×16 border/subtle
/// divider, the grey filters to add; pinned right, "Save search" (while the
/// search is not saved, Figma 414:47187) and the Sort chip. One line:
/// grey chips drop from the end first, then the query chips scroll,
/// clipped 10 before Sort (`FilterBarLayout`).
struct SearchFilterBar: View {
    /// The main window model.
    let model: AppModel
    /// The bar's width.
    @State private var barWidth: CGFloat = 0
    /// The width of what is pinned right: the Sort chip, with "Save search" while it shows.
    @State private var sortWidth: CGFloat = 0
    /// Each chip's natural width, by chip id (measured off screen).
    @State private var chipWidths: [String: CGFloat] = [:]

    /// The bar.
    var body: some View {
        let chips: FilterChipSet = model.filterChips
        let available: CGFloat = barWidth > 0 ? barWidth - 32 : .infinity
        let fit: FilterBarFit = FilterBarLayout.fit(
            available: available, queryWidths: chips.query.map { chipWidths[$0.id] ?? 0 },
            suggestionWidths: chips.suggestions.map { chipWidths[$0.id] ?? 0 }, sortWidth: sortWidth)
        let suggestions: [FilterChip] = Array(chips.suggestions.prefix(fit.suggestionCount))
        HStack(spacing: 0) {
            if fit.scrollsQuery {
                ScrollView(.horizontal, showsIndicators: false) {
                    row(chips.query)
                }
                .frame(width: FilterBarLayout.scrollWidth(available: available, sortWidth: sortWidth))
                Spacer(minLength: FilterBarLayout.scrollSortGap)
            } else {
                HStack(spacing: FilterBarLayout.gap) {
                    row(chips.query)
                    if FilterBarLayout.showsDivider(queryCount: chips.query.count, suggestionCount: suggestions.count) {
                        Rectangle().fill(Palette.borderSubtle).frame(width: FilterBarLayout.dividerWidth, height: Metrics.scaled(16))
                    }
                    row(suggestions)
                }
                Spacer(minLength: FilterBarLayout.sortGap)
            }
            // "Save search" and Sort stay pinned right; the chips make room for both.
            HStack(spacing: FilterBarLayout.gap) {
                if model.showsSaveSearch {
                    SaveSearchLink(model: model)
                }
                SortChip(model: model)
            }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sortWidth = $0 }
        }
        // Take the width offered, never the chips' natural width, so a narrow
        // window measures its real width (chips past it are clipped until the
        // fit drops or scrolls them).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(alignment: .topLeading) {
            measurer(chips.query + chips.suggestions)
        }
        .background(Palette.window)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .padding(.bottom, 1)
    }

    /// Chips 6 apart.
    ///
    /// - Parameter chips: The chips.
    /// - Returns: The row (empty for none).
    private func row(_ chips: [FilterChip]) -> some View {
        HStack(spacing: FilterBarLayout.gap) {
            ForEach(chips) { chip in
                FilterChipView(
                    chip: chip,
                    onClick: { model.clickFilterChip(chip) },
                    onRemove: { model.removeFilterChip(chip) })
            }
        }
    }

    /// Invisible copies of every chip at their natural width, to measure them.
    ///
    /// - Parameter chips: All chips, shown or not.
    /// - Returns: The hidden measuring views.
    private func measurer(_ chips: [FilterChip]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(chips) { chip in
                FilterChipView(chip: chip, onClick: {}, onRemove: {})
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidths[chip.id] = $0 }
            }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The Sort chip (Figma 156:19737): "Sort:" (Callout, text/tertiary), the
/// order (Callout, text/primary) and a 12 pt chevron (text/tertiary), 4
/// apart, padding 3/6/3/8, radius 6; bg/selected while its menu is open,
/// bg/hover under the pointer. A click opens or closes the menu.
struct SortChip: View {
    /// The main window model.
    let model: AppModel
    /// Whether the pointer is over it.
    @State private var isHovered: Bool = false

    /// The chip.
    var body: some View {
        Button {
            model.toggleSortMenu()
        } label: {
            HStack(spacing: 4) {
                Text("Sort:")
                    .foregroundStyle(Palette.faintText(isSelected: model.sortMenu != nil))
                Text(model.searchSort.title)
                    .foregroundStyle(Palette.textPrimary)
                IconView(.chevronDown, size: Metrics.scaled(12), color: Palette.textTertiary)
            }
            .font(Typography.callout)
            .frame(height: Metrics.scaled(16))
            .padding(.top, 3)
            .padding(.bottom, 3)
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .anchorPreference(key: SortChipAnchorKey.self, value: .bounds) { $0 }
        .accessibilityLabel("Sort: \(model.searchSort.title)")
        .menuOpenerAccessibility(isOpen: model.sortMenu != nil)
    }

    /// The chip's background.
    private var fill: Color {
        if model.sortMenu != nil {
            return Palette.selected
        }
        return isHovered ? Palette.hover : Color.clear
    }
}

/// Where the Sort chip is, so the window can place its menu under it.
struct SortChipAnchorKey: PreferenceKey {
    /// No chip on screen: `nil`.
    static let defaultValue: Anchor<CGRect>? = nil

    /// Keep the chip's anchor.
    ///
    /// - Parameters:
    ///   - value: The value so far.
    ///   - nextValue: The next one.
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}
