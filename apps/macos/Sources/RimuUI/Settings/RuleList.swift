import AppKit
import RimuCore
import SwiftUI

/// The rules and "Add rule" in their bordered list. A rule's whole row is
/// the handle that drags it to another place among its account's rules
/// (Figma "Settings · Rules, dragging a rule" 692:98851): the row lifts and
/// follows the pointer up and down, the others make room, and an empty row
/// in bg/hover shows where it will land. Esc puts it back. A right-click on
/// a row opens its menu (`RuleMenuView`).
struct RuleList: View {
    /// The window model (the actions).
    let model: AppModel
    /// The rules, the drag and the open menu.
    let rules: RulesModel

    /// Finds the row under a right-click.
    @State private var rightClicks: RowRightClicks<Int64> = RowRightClicks()
    /// Esc while a row is dragged.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Whether Esc ended the drag while the button is still down.
    @State private var isCancelled: Bool = false
    /// The view behind the list, to scroll the pane when a row is dragged past its edge.
    @State private var anchor: RowAnchor = RowAnchor()
    /// Whether the pointer is dragging a row; it also ends when the system takes the drag away.
    @GestureState private var isDragging: Bool = false
    /// Whether the rows make room at once instead of sliding.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool

    /// The space the pointer is followed in.
    private static let space: String = "rules"
    /// The height of a rule's row.
    private static var rowHeight: CGFloat { Metrics.scaled(54) }

    /// The list, with the dragged row over it.
    var body: some View {
        let rows: [RuleListRow] = model.ruleRows
        VStack(spacing: 0) {
            ForEach(rows) { row in
                ruleRow(row)
            }
            addButton
        }
        .padding(2)
        .frame(width: 616)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // Over the list's clip, so its shadow falls outside too.
        .overlay(alignment: .topLeading) {
            if let drag = rules.drag, let index = rows.firstIndex(where: { $0.id == drag.ruleID }) {
                RuleRow(row: rows[index], look: .lifted, onToggle: { _ in }, onEdit: {}, onRemove: {})
                    .frame(width: 612)
                    .offset(x: 2, y: 2 + CGFloat(index) * Self.rowHeight + drag.offset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(.named(Self.space))
        .background(RowRightClickArea(clicks: rightClicks))
        .background(RowAnchorView(anchor: anchor))
        .background(WindowReader { keys.window = $0 })
        .onAppear(perform: watchRightClicks)
        .onDisappear {
            keys.stop()
            rules.cancelDrag()
            rules.closeMenu()
        }
        .onChange(of: rules.drag?.ruleID) { _, dragged in
            if dragged == nil {
                keys.stop()
            } else {
                keys.start { key in handle(key) }
            }
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging {
                // Already dropped, unless the system took the drag away.
                rules.cancelDrag()
                isCancelled = false
            }
        }
    }

    /// The row "Add rule".
    private var addButton: some View {
        Button {
            model.beginAddRule()
        } label: {
            HStack(spacing: 8) {
                IconView(.plus, size: Metrics.scaled(14))
                    .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                Text("Add rule")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(height: Metrics.scaled(18))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .padding(.leading, 12)
            .frame(height: Metrics.scaled(34))
        }
        .buttonStyle(SettingsRowButtonStyle(normal: Palette.window, isSelected: false))
    }

    /// A rule's row in the list: moved out of the dragged rule's way, or
    /// the empty row where that one will land.
    ///
    /// - Parameter row: The rule.
    /// - Returns: The row with its drag, menu and actions.
    private func ruleRow(_ row: RuleListRow) -> some View {
        let shift: CGFloat = CGFloat(rules.shift(of: row.id)) * Self.rowHeight
        return RuleRow(
            row: row, look: look(of: row.id),
            onToggle: { enabled in Task { await model.setRuleEnabled(row.id, enabled: enabled) } },
            onEdit: { model.beginEditRule(row.id) },
            onRemove: { Task { await model.removeRule(row.id) } },
            order: RuleRowOrder(
                moves: rules.moves(for: row.id), isMenuOpen: rules.menu?.ruleID == row.id,
                onMove: { model.startMovingRule(row.id, by: $0) },
                onShowMenu: { rules.openMenu(for: row.id, at: $0) })
        )
        .rowMenu(row.id, clicks: rightClicks, ringed: rules.menu?.ruleID == row.id, cornerRadius: 6)
        .offset(y: shift)
        .animation(
            rules.drag == nil ? nil : Motion.animation(.easeOut(duration: 0.15), reduce: reduceMotion), value: shift
        )
        .gesture(drag(of: row.id))
    }

    /// How a rule's row is drawn now.
    ///
    /// - Parameter ruleID: The rule.
    /// - Returns: The look.
    private func look(of ruleID: Int64) -> RuleRowLook {
        if let drag = rules.drag {
            return drag.ruleID == ruleID ? .gap : .still
        }
        return rules.menu?.ruleID == ruleID || rules.snapshotHoveredRuleID == ruleID ? .highlighted : .plain
    }

    /// The drag that moves a rule.
    ///
    /// - Parameter ruleID: The rule.
    /// - Returns: The gesture.
    private func drag(of ruleID: Int64) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard !isCancelled else {
                    return
                }
                rules.dragRule(ruleID, by: value.location.y - value.startLocation.y, rowHeight: Self.rowHeight)
                if rules.drag != nil, let event = NSApp.currentEvent, event.type == .leftMouseDragged {
                    anchor.view?.autoscroll(with: event)
                }
            }
            .onEnded { _ in
                if !isCancelled {
                    model.dropRule()
                }
            }
    }

    /// Take the keys while a row is dragged: Esc puts it back.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the others do nothing meanwhile.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .close:
            isCancelled = true
            rules.cancelDrag()
        case .up, .down, .run:
            break
        }
        return true
    }

    /// Open the menu for a right-clicked row; a right-click on the open
    /// menu itself does nothing, and one anywhere else closes it.
    private func watchRightClicks() {
        let rules: RulesModel = self.rules
        rightClicks.onRow = { ruleID, point, window in
            if let menu = rules.menu, RuleMenuView.frame(of: menu, in: window).contains(point) {
                return
            }
            rules.openMenu(for: ruleID, at: point)
        }
        rightClicks.onMiss = {
            rules.closeMenu()
        }
    }
}
