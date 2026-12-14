import SwiftUI

/// Shows the open pop-up menu of a Settings pane over the pane, placed by
/// `PopUpMenuPlacement`: under its row, right edges aligned (Figma
/// 243:32560, 243:32604, 356:43685), or for "Add language" left-aligned
/// over the row's lower edge (455:54428); a click outside closes it, and
/// while it is open the arrows, Return and Esc go to it. Rows mark
/// themselves with `popUpMenuAnchor(_:)`.
struct PopUpMenuHost: ViewModifier {
    /// The window model (the open menu, its rows, the choice).
    let model: AppModel
    /// Arrows, Return and Esc while a menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// The pane with the open menu over it.
    ///
    /// - Parameter content: The pane.
    /// - Returns: The pane and the menu layer.
    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(GeneralRowBounds.self) { bounds in
                GeometryReader { proxy in
                    if let state = model.settings.generalMenu, let anchor = bounds[state.menu] {
                        menuLayer(state, row: proxy[anchor], paneHeight: proxy.size.height)
                    }
                }
            }
            .background(WindowReader { keys.window = $0 })
            .onChange(of: model.settings.generalMenu?.menu, initial: true) { _, menu in
                if menu == nil {
                    keys.stop()
                } else {
                    keys.start { key in handle(key) }
                }
            }
            .onDisappear {
                keys.stop()
                model.settings.closeGeneralMenu()
            }
    }

    /// The click-outside area and the open menu at its row.
    ///
    /// - Parameters:
    ///   - state: The open menu.
    ///   - row: Its row's frame in the pane.
    ///   - paneHeight: The pane's height, for a menu that does not fit below its row.
    /// - Returns: The layer.
    private func menuLayer(_ state: GeneralMenuState, row: CGRect, paneHeight: CGFloat) -> some View {
        let rows: [GeneralMenuRow] = model.generalMenuRows(state.menu)
        let placement: PopUpMenuPlacement = PopUpMenuPlacement(menu: state.menu)
        let origin: CGPoint = placement.origin(row: row, rowCount: rows.count, paneHeight: paneHeight)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.settings.closeGeneralMenu() }
            PopUpMenu(
                rows: rows, highlighted: state.highlighted, maxVisibleRows: placement.maxVisibleRows, peek: placement.peek,
                accessibilityName: state.menu.accessibilityName,
                onHover: { model.settings.highlightGeneralMenuRow($0) },
                onChoose: { model.chooseGeneralMenuRow($0) }
            )
            .offset(x: origin.x, y: origin.y)
        }
    }

    /// Handle a key while a menu is open.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            model.moveGeneralMenuHighlight(by: -1)
        case .down:
            model.moveGeneralMenuHighlight(by: 1)
        case .run:
            model.chooseHighlightedGeneralMenuRow()
        case .close:
            model.settings.closeGeneralMenu()
        }
        return true
    }
}

extension View {
    /// Show the pane's open pop-up menu over it (see `PopUpMenuHost`).
    ///
    /// - Parameter model: The window model.
    /// - Returns: The pane with its menu layer.
    func popUpMenuHost(_ model: AppModel) -> some View {
        modifier(PopUpMenuHost(model: model))
    }

    /// Mark a row as the one a pop-up menu hangs under.
    ///
    /// - Parameter menu: The row's menu.
    /// - Returns: The row, reporting its frame.
    func popUpMenuAnchor(_ menu: GeneralMenu) -> some View {
        anchorPreference(key: GeneralRowBounds.self, value: .bounds) { [menu: $0] }
    }
}

/// The frames of the rows that own a pop-up menu.
struct GeneralRowBounds: PreferenceKey {
    /// No rows.
    static let defaultValue: [GeneralMenu: Anchor<CGRect>] = [:]

    /// Collect the rows.
    ///
    /// - Parameters:
    ///   - value: The rows so far.
    ///   - nextValue: More rows.
    static func reduce(value: inout [GeneralMenu: Anchor<CGRect>], nextValue: () -> [GeneralMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Where a Settings pop-up menu sits relative to its row, and how many rows
/// it shows before it scrolls.
struct PopUpMenuPlacement: Equatable {
    /// How far the menu's left edge is from the row's left edge; `nil`
    /// aligns the right edges.
    let leadingInset: CGFloat?
    /// How far the menu's top overlaps the row's bottom edge.
    let overlap: CGFloat
    /// The most rows shown at once; more scroll. `nil` shows every row.
    let maxVisibleRows: Int?
    /// How much of the next row shows while the menu scrolls.
    let peek: CGFloat

    /// The placement of a menu.
    ///
    /// - Parameter menu: Which menu.
    init(menu: GeneralMenu) {
        switch menu {
        case .newMailAccount, .undoSend, .quotedMessages, .signaturePosition, .textSize:
            self.leadingInset = nil
            self.overlap = 0
            self.maxVisibleRows = nil
            self.peek = 0
        case .emailFont:
            // Figma 466:54887: 2 below the 42 pt row (8 under its button),
            // right edges aligned, eight rows (234 high) then it scrolls.
            self.leadingInset = nil
            self.overlap = -2
            self.maxVisibleRows = 8
            self.peek = 0
        case .translateTo:
            self.leadingInset = nil
            self.overlap = 0
            self.maxVisibleRows = 8
            self.peek = 0
        case .addReadLanguage, .addAlwaysLanguage:
            // Figma 455:54428: 8 in from the list's left edge (7 from the
            // row inside its border), its top 4 above the row's bottom,
            // 246 high: eight rows and 12 pt of the ninth.
            self.leadingInset = 7
            self.overlap = 4
            self.maxVisibleRows = 8
            self.peek = Metrics.scaled(12)
        }
    }

    /// The menu's top-left corner in the pane.
    ///
    /// - Parameters:
    ///   - row: The row's frame in the pane.
    ///   - rowCount: How many rows the menu has.
    ///   - paneHeight: The pane's height.
    /// - Returns: Under the row; above it when the menu would run past the
    ///   pane's bottom and fits above.
    func origin(row: CGRect, rowCount: Int, paneHeight: CGFloat) -> CGPoint {
        let height: CGFloat = PopUpMenu.height(rowCount: rowCount, maxVisibleRows: maxVisibleRows, peek: peek)
        let x: CGFloat = leadingInset.map { row.minX + $0 } ?? row.maxX - PopUpMenu.width
        let below: CGFloat = row.maxY - overlap
        let above: CGFloat = row.minY + overlap - height
        let y: CGFloat = below + height > paneHeight && above >= 0 ? above : below
        return CGPoint(x: x, y: y)
    }
}
