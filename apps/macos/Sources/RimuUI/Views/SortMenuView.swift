import SwiftUI

/// The Sort menu (Figma "Sort menu" 156:19742): 200 wide, its right edge on
/// the chip's, 4 below it; radius 10, bg/elevated, a 1 pt border/subtle, the
/// Popover shadow, padding 6. Rows "Relevance", "Newest first", "Oldest
/// first" (Body, padding 6/10, 8 apart, radius 8; bg/hover when
/// highlighted), a 14 pt check (text/accent) on the current order. Up/Down
/// move, Return or a click chooses, Esc or a click outside closes.
struct SortMenuView: View {
    /// The main window model.
    let model: AppModel
    /// The chip's frame in the overlay's coordinates.
    let chip: CGRect
    /// Arrows, Return and Esc while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// The click-outside area and the menu.
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.closeSortMenu() }
            menu
                .offset(x: chip.maxX - Self.width, y: chip.maxY + 4)
        }
        .background(WindowReader { keys.window = $0 })
        .onAppear { keys.start { key in handle(key) } }
        .onDisappear { keys.stop() }
    }

    /// The menu's width.
    static var width: CGFloat { Metrics.scaled(200) }

    /// The menu card.
    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(SearchResultsSort.allCases, id: \.self) { sort in
                Button {
                    Task { await model.chooseSort(sort) }
                } label: {
                    HStack(spacing: 8) {
                        Text(sort.title)
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                        if sort == model.searchSort {
                            IconView(.check, size: Metrics.scaled(14), color: Palette.textAccent)
                                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .frame(height: Metrics.scaled(30))
                    .background(
                        model.sortMenu?.highlighted == sort ? Palette.hover : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside {
                        model.highlightSort(sort)
                    }
                }
                .menuItemAccessibility(
                    title: sort.title, selected: model.sortMenu?.highlighted == sort, checked: sort == model.searchSort,
                    focusOnOpen: sort == (model.sortMenu?.highlighted ?? model.searchSort))
            }
        }
        .padding(6)
        .frame(width: Self.width)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One layer, so the shadow falls around the card only, not around each chip.
        .compositingGroup()
        .popoverShadow()
        .menuAccessibility(label: "Sort")
    }

    /// Handle a menu key.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            model.moveSortHighlight(by: -1)
        case .down:
            model.moveSortHighlight(by: 1)
        case .run:
            if let sort = model.sortMenu?.highlighted {
                Task { await model.chooseSort(sort) }
            }
        case .close:
            model.closeSortMenu()
        }
        return true
    }
}
