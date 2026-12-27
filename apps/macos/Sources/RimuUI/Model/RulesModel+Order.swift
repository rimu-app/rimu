import CoreGraphics
import Foundation
import RimuCore

/// Dragging a rule in Settings › Rules, and its right-click menu.
extension RulesModel {
    /// The ids of an account's rules in running order.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The ids.
    func order(ofAccount accountID: Int64) -> [Int64] {
        rules.filter { $0.accountId == accountID }
            .sorted { $0.position != $1.position ? $0.position < $1.position : $0.id < $1.id }
            .map(\.id)
    }

    /// Where a rule is among its account's rules.
    ///
    /// - Parameter ruleID: The rule.
    /// - Returns: Its account and place, and how many rules the account has; `nil` for an unknown rule.
    func place(of ruleID: Int64) -> (accountID: Int64, index: Int, count: Int)? {
        guard let rule = rules.first(where: { $0.id == ruleID }) else {
            return nil
        }
        let order: [Int64] = order(ofAccount: rule.accountId)
        return order.firstIndex(of: ruleID).map { (rule.accountId, $0, order.count) }
    }

    /// The moves a rule can make: none past the ends of its account's rules.
    ///
    /// - Parameter ruleID: The rule.
    /// - Returns: The moves, in menu order.
    public func moves(for ruleID: Int64) -> [OrderMove] {
        guard let place = place(of: ruleID) else {
            return []
        }
        return OrderMove.allCases.filter { (0..<place.count).contains(place.index + $0.step) }
    }

    /// Show an account's rules in a new order before it is saved.
    ///
    /// - Parameters:
    ///   - order: The ids of its rules in the new order.
    func show(order: [Int64]) {
        for (place, id) in order.enumerated() {
            if let index = rules.firstIndex(where: { $0.id == id }) {
                rules[index].position = Int64(place + 1)
            }
        }
    }

    /// Show a rule as the store has it now, whether or not the list can be
    /// read. The order shown stays, which may not be saved yet.
    ///
    /// - Parameters:
    ///   - rule: The rule.
    ///   - order: The ids of its account's rules in running order.
    func showStored(_ rule: RuleInfo, order: [Int64]) {
        let shown: [Int64] = self.order(ofAccount: rule.accountId)
        rules.removeAll { $0.id == rule.id }
        rules.append(rule)
        show(order: RuleOrder.applying(shown, to: order))
        orders[rule.accountId]?.confirmed = order
        forgetOlderReads()
    }

    /// Take a rule that the store no longer has off the list, whether or not
    /// that can be read.
    ///
    /// - Parameter ruleID: The rule.
    func showRemoved(_ ruleID: Int64) {
        rules.removeAll { $0.id == ruleID }
        forgetOlderReads()
    }

    /// Show a rule that was saved from the editor: at its place, or after
    /// the others when it is new to its account.
    ///
    /// - Parameters:
    ///   - ruleID: Its id.
    ///   - draft: What was saved.
    func showSaved(_ ruleID: Int64, as draft: RuleDraftInfo) {
        let stored: [Int64] = orders[draft.accountId]?.confirmed ?? order(ofAccount: draft.accountId)
        let rule: RuleInfo = RuleInfo(
            id: ruleID, accountId: draft.accountId, name: draft.name, enabled: draft.enabled, mode: draft.mode,
            position: 0, conditions: draft.conditions, actions: draft.actions)
        showStored(rule, order: stored.contains(ruleID) ? stored : stored + [ruleID])
    }

    // MARK: Dragging

    /// The pointer drags a rule's row. The first call lifts it; an
    /// account's only rule stays where it is.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - distance: How far the pointer is from where it was pressed, down is positive.
    ///   - rowHeight: The height of a row.
    public func dragRule(_ ruleID: Int64, by distance: CGFloat, rowHeight: CGFloat) {
        if drag?.ruleID != ruleID {
            guard editor == nil, let place = place(of: ruleID), place.count > 1 else {
                return
            }
            menu = nil
            drag = RuleDrag(ruleID: ruleID, accountID: place.accountID, start: place.index, count: place.count)
        }
        drag?.move(by: distance, rowHeight: rowHeight)
    }

    /// Let go of the dragged rule without moving it.
    public func cancelDrag() {
        drag = nil
    }

    /// How many rows a rule's row moves to make room for the dragged one.
    ///
    /// - Parameter ruleID: The rule.
    /// - Returns: Rows down (negative is up); 0 without a drag and in other accounts.
    func shift(of ruleID: Int64) -> Int {
        guard let drag, let place = place(of: ruleID), place.accountID == drag.accountID else {
            return 0
        }
        return drag.shift(ofRowAt: place.index)
    }

    // MARK: The menu

    /// Open the right-click menu of a rule's row; not under the editor or during a drag.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - point: The click, in the window's coordinates (top-left origin).
    public func openMenu(for ruleID: Int64, at point: CGPoint) {
        guard editor == nil, drag == nil, place(of: ruleID) != nil else {
            return
        }
        menu = RuleMenuState(ruleID: ruleID, point: point, highlighted: nil)
    }

    /// Close the menu without choosing.
    public func closeMenu() {
        menu = nil
    }

    /// The pointer moved over an item; one that cannot be chosen is not highlighted.
    ///
    /// - Parameter move: The item.
    public func highlightMenu(_ move: OrderMove) {
        guard let menu, moves(for: menu.ruleID).contains(move) else {
            return
        }
        self.menu?.highlighted = move
    }

    /// Up or Down in the open menu: the nearest item that way that can be chosen.
    ///
    /// - Parameter delta: +1 for Down, -1 for Up.
    public func moveMenuHighlight(by delta: Int) {
        guard let menu else {
            return
        }
        let choosable: [OrderMove] = moves(for: menu.ruleID)
        guard let current = menu.highlighted.flatMap({ choosable.firstIndex(of: $0) }) else {
            self.menu?.highlighted = delta > 0 ? choosable.first : choosable.last
            return
        }
        self.menu?.highlighted = choosable[min(max(current + delta, 0), choosable.count - 1)]
    }
}
