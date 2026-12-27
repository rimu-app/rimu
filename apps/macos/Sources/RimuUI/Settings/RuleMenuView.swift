import SwiftUI

/// The right-click menu of a rule's row (Figma "Settings · Rules, menu"
/// 692:98992), drawn over the Settings window: "Move Up" and "Move Down",
/// 228 wide, opening at the click, leftwards or upwards where it would
/// leave the window. The first rule of an account cannot move up and its
/// last cannot move down. Up/Down move, Return or a click chooses, Esc or a
/// click outside closes.
struct RuleMenuView: View {
    /// The window model (the choice).
    let model: AppModel
    /// The open menu.
    let menu: RuleMenuState
    /// Arrows, Return and Esc while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// The menu's size.
    static var size: CGSize {
        CGSize(
            width: RowMenu.width(scale: Metrics.factor),
            height: PopUpMenu.height(rowCount: OrderMove.allCases.count, maxVisibleRows: nil))
    }

    /// Where an open menu is in its window.
    ///
    /// - Parameters:
    ///   - menu: The menu.
    ///   - window: The window's size.
    /// - Returns: The frame, top-left origin.
    static func frame(of menu: RuleMenuState, in window: CGSize) -> CGRect {
        CGRect(origin: RowMenu.origin(click: menu.point, size: size, in: window), size: size)
    }

    /// The click-outside area and the menu card.
    var body: some View {
        let moves: [OrderMove] = model.rules.moves(for: menu.ruleID)
        GeometryReader { proxy in
            let frame: CGRect = proxy.frame(in: .global)
            let origin: CGPoint = RowMenu.origin(
                click: CGPoint(x: menu.point.x - frame.minX, y: menu.point.y - frame.minY), size: Self.size,
                in: frame.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { model.rules.closeMenu() }
                PopUpMenu(
                    rows: OrderMove.allCases.map { move in
                        GeneralMenuRow(title: move.title, dotIndex: nil, isCurrent: false, isEnabled: moves.contains(move))
                    },
                    highlighted: menu.highlighted.flatMap(OrderMove.allCases.firstIndex(of:)), width: Self.size.width,
                    onHover: { model.rules.highlightMenu(OrderMove.allCases[$0]) },
                    onChoose: { model.chooseRuleMenu(OrderMove.allCases[$0]) }
                )
                .offset(x: origin.x, y: origin.y)
            }
        }
        .background(WindowReader { keys.window = $0 })
        .onAppear { keys.start { key in handle(key) } }
        .onDisappear { keys.stop() }
    }

    /// Handle a menu key.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            model.rules.moveMenuHighlight(by: -1)
        case .down:
            model.rules.moveMenuHighlight(by: 1)
        case .run:
            model.chooseRuleMenu(model.rules.menu?.highlighted)
        case .close:
            model.rules.closeMenu()
        }
        return true
    }
}
