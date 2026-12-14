import SwiftUI

/// The All tabs menu (Figma 130:10456), an in-window popover under the tab
/// bar: 340 wide, its right edge 12 from the window's, 94 from the top;
/// radius 10, bg/elevated, a 1 pt border/subtle, the Popover shadow,
/// padding 6. One Palette row per tab (the shown tab Selected, the focused
/// one bg/hover), up to twelve, then the list scrolls. Up/Down move, Return
/// or a click shows the tab, Esc or a click outside closes.
struct TabsMenuView: View {
    /// The main window model.
    let model: AppModel
    /// Arrows, Return and Esc while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// The click-outside area and the menu.
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.tabs.closeMenu() }
            menu
                // Under the toolbar (52) and the tab bar (38 and its 1 pt border), 3 below.
                .padding(.top, Metrics.scaled(52) + Metrics.scaled(38) + 1 + 3)
                .padding(.trailing, 12)
        }
        // Measured from the window's top edge, like the toolbar and tab bar.
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowReader { keys.window = $0 })
        .onAppear { keys.start { key in handle(key) } }
        .onDisappear { keys.stop() }
    }

    /// The menu card.
    private var menu: some View {
        let rows: [TabsMenuRow] = model.tabsMenuRows
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        Button {
                            model.tabs.chooseMenuRow(row.id)
                        } label: {
                            PaletteRowView(icon: row.icon, title: row.title, key: row.key, state: state(of: row))
                                .frame(height: TabsMenuLayout.rowHeight(scale: Metrics.factor))
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { model.tabs.focusMenuRow(row.id) }
                        }
                        .id(row.id)
                        .menuItemAccessibility(
                            title: row.title, trailing: row.key.map(MenuAccessibility.spokenKey),
                            selected: row.id == model.tabs.menuFocus, checked: row.isActive,
                            focusOnOpen: row.id == (model.tabs.menuFocus ?? rows.first?.id))
                    }
                }
                .padding(TabsMenuLayout.padding)
            }
            .scrollDisabled(!TabsMenuLayout.scrolls(rows: rows.count))
            .scrollIndicators(.automatic)
            .onChange(of: model.tabs.menuFocus, initial: true) { _, focus in
                proxy.scrollTo(focus)
            }
        }
        .frame(
            width: TabsMenuLayout.width(scale: Metrics.factor),
            height: TabsMenuLayout.height(rows: rows.count, scale: Metrics.factor))
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .popoverShadow()
        .menuAccessibility(label: "Tabs")
    }

    /// A row's look: Selected for the shown tab, bg/hover for the focused one.
    ///
    /// - Parameter row: The row.
    /// - Returns: The state.
    private func state(of row: TabsMenuRow) -> PaletteRowView.State {
        if row.isActive {
            return .selected
        }
        return row.id == model.tabs.menuFocus ? .hovered : .normal
    }

    /// Carry out a menu key.
    ///
    /// - Parameter key: The key.
    /// - Returns: Always `true`: the menu takes these keys while open.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            model.tabs.moveMenuFocus(by: -1)
        case .down:
            model.tabs.moveMenuFocus(by: 1)
        case .run:
            model.tabs.chooseMenuFocus()
        case .close:
            model.tabs.closeMenu()
        }
        return true
    }
}
