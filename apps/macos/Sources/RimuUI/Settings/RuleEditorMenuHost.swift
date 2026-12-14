import SwiftUI

/// Where a rule editor menu hangs and how big it is (Figma 367:44483 the
/// action menu, 370:44751 the field menu, 370:44928 the test menu).
struct RuleEditorMenuPlacement: Equatable {
    /// The gap between a button and its menu.
    static let gap: CGFloat = 4
    /// The space kept under a menu that fits neither under nor over its button.
    static let edgeMargin: CGFloat = 8
    /// The most labels or folders shown at once; more scroll.
    static let maxMailboxRows: Int = 12

    /// The menu's width.
    let width: CGFloat
    /// Whether the menu's right edge is the button's (else their left edges meet).
    let alignsTrailing: Bool
    /// The most rows shown at once, if limited.
    let maxVisibleRows: Int?

    /// The placement of a menu.
    ///
    /// - Parameters:
    ///   - menu: Which menu.
    ///   - buttonWidth: The width of its button.
    init(menu: RuleEditorMenu, buttonWidth: CGFloat) {
        switch menu {
        case .account, .mode:
            // At the panel's right edge, like General's menus.
            width = PopUpMenu.width
            alignsTrailing = true
            maxVisibleRows = nil
        case .field, .action:
            width = PopUpMenu.width
            alignsTrailing = false
            maxVisibleRows = nil
        case .test:
            width = Metrics.scaled(160)
            alignsTrailing = false
            maxVisibleRows = nil
        case .mailbox:
            width = buttonWidth
            alignsTrailing = false
            maxVisibleRows = Self.maxMailboxRows
        }
    }

    /// The menu's top-left corner: 4 under its button; 4 over it when it
    /// would otherwise run past the bottom of the window; and when it fits
    /// neither way, as low as it can be with `edgeMargin` under it.
    ///
    /// - Parameters:
    ///   - button: The button's frame in the window.
    ///   - rowCount: How many rows the menu has.
    ///   - containerHeight: The window's height.
    /// - Returns: The corner.
    func origin(button: CGRect, rowCount: Int, containerHeight: CGFloat) -> CGPoint {
        let height: CGFloat = PopUpMenu.height(rowCount: rowCount, maxVisibleRows: maxVisibleRows)
        let x: CGFloat = alignsTrailing ? button.maxX - width : button.minX
        let below: CGFloat = button.maxY + Self.gap
        let above: CGFloat = button.minY - Self.gap - height
        if below + height <= containerHeight {
            return CGPoint(x: x, y: below)
        }
        if above >= 0 {
            return CGPoint(x: x, y: above)
        }
        return CGPoint(x: x, y: max(containerHeight - height - Self.edgeMargin, 0))
    }
}

/// Shows the rule editor's open pop-up menu over the dialog; a click
/// outside closes it, and while it is open the arrows, Return and Esc go
/// to it. Buttons mark themselves with `ruleEditorMenuAnchor(_:)`.
struct RuleEditorMenuHost: ViewModifier {
    /// The editor (the open menu, its rows, the choice).
    let editor: RuleEditorModel
    /// Arrows, Return and Esc while a menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// The dialog with the open menu over it.
    ///
    /// - Parameter content: The dialog.
    /// - Returns: The dialog and the menu layer.
    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(RuleEditorMenuBounds.self) { bounds in
                GeometryReader { proxy in
                    if let state = editor.openMenu, let anchor = bounds[state.menu] {
                        menuLayer(state, button: proxy[anchor], containerHeight: proxy.size.height)
                    }
                }
            }
            .background(WindowReader { keys.window = $0 })
            .onChange(of: editor.openMenu?.menu, initial: true) { _, menu in
                if menu == nil {
                    keys.stop()
                } else {
                    keys.start { key in handle(key) }
                }
            }
            .onDisappear {
                keys.stop()
                editor.closeMenu()
            }
    }

    /// The click-outside area and the open menu by its button.
    ///
    /// - Parameters:
    ///   - state: The open menu.
    ///   - button: Its button's frame in the window.
    ///   - containerHeight: The window's height.
    /// - Returns: The layer.
    private func menuLayer(_ state: RuleEditorMenuState, button: CGRect, containerHeight: CGFloat) -> some View {
        let rows: [GeneralMenuRow] = editor.menuRows(state.menu)
        let placement: RuleEditorMenuPlacement = RuleEditorMenuPlacement(menu: state.menu, buttonWidth: button.width)
        let origin: CGPoint = placement.origin(button: button, rowCount: rows.count, containerHeight: containerHeight)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { editor.closeMenu() }
            PopUpMenu(
                rows: rows, highlighted: state.highlighted, width: placement.width,
                maxVisibleRows: placement.maxVisibleRows, accessibilityName: state.menu.accessibilityName,
                onHover: { editor.highlightMenuRow($0) },
                onChoose: { editor.chooseMenuRow($0) }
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
            editor.moveMenuHighlight(by: -1)
        case .down:
            editor.moveMenuHighlight(by: 1)
        case .run:
            editor.chooseHighlightedMenuRow()
        case .close:
            editor.closeMenu()
        }
        return true
    }
}

extension View {
    /// Mark a button as the one a rule editor menu hangs under.
    ///
    /// - Parameter menu: The button's menu.
    /// - Returns: The button, reporting its frame.
    func ruleEditorMenuAnchor(_ menu: RuleEditorMenu) -> some View {
        anchorPreference(key: RuleEditorMenuBounds.self, value: .bounds) { [menu: $0] }
    }
}

/// The frames of the rule editor's pop-up buttons.
struct RuleEditorMenuBounds: PreferenceKey {
    /// No buttons.
    static let defaultValue: [RuleEditorMenu: Anchor<CGRect>] = [:]

    /// Collect the buttons.
    ///
    /// - Parameters:
    ///   - value: The buttons so far.
    ///   - nextValue: More buttons.
    static func reduce(value: inout [RuleEditorMenu: Anchor<CGRect>], nextValue: () -> [RuleEditorMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}
