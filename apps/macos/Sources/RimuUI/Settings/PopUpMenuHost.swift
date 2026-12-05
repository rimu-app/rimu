import SwiftUI

/// Shows the open pop-up menu of a Settings pane over the pane: the menu
/// hangs under its row, right edges aligned (Figma 243:32560, 243:32604,
/// 356:43685); a click outside closes it, and while it is open the arrows,
/// Return and Esc go to it. Rows mark themselves with `popUpMenuAnchor(_:)`.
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
                        menuLayer(state, row: proxy[anchor])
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

    /// The click-outside area and the open menu under its row.
    ///
    /// - Parameters:
    ///   - state: The open menu.
    ///   - row: Its row's frame in the pane.
    /// - Returns: The layer.
    private func menuLayer(_ state: GeneralMenuState, row: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.settings.closeGeneralMenu() }
            PopUpMenu(
                rows: model.generalMenuRows(state.menu), highlighted: state.highlighted,
                onHover: { model.settings.highlightGeneralMenuRow($0) },
                onChoose: { model.chooseGeneralMenuRow($0) }
            )
            .offset(x: row.maxX - PopUpMenu.width, y: row.maxY)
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
