import Foundation
import RimuCore

/// Changing the order an account's rules run in.
extension AppModel {
    /// Drop the dragged rule where it is now.
    ///
    /// - Returns: The save.
    @discardableResult
    func dropRule() -> Task<Void, Never> {
        guard let drag = rules.drag else {
            return Task {}
        }
        rules.cancelDrag()
        return startMovingRule(drag.ruleID, to: drag.place)
    }

    /// Choose an item of the open right-click menu and close it.
    ///
    /// - Parameter move: The item; `nil` (nothing highlighted) and one that cannot be chosen do nothing.
    /// - Returns: The save.
    @discardableResult
    func chooseRuleMenu(_ move: OrderMove?) -> Task<Void, Never> {
        guard let move, let menu = rules.menu, rules.moves(for: menu.ruleID).contains(move) else {
            return Task {}
        }
        rules.closeMenu()
        return startMovingRule(menu.ruleID, by: move)
    }

    /// Move a rule one place up or down among its account's rules.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - move: The direction.
    /// - Returns: The save.
    @discardableResult
    func startMovingRule(_ ruleID: Int64, by move: OrderMove) -> Task<Void, Never> {
        guard let place = rules.place(of: ruleID) else {
            return Task {}
        }
        return startMovingRule(ruleID, to: place.index + move.step)
    }

    /// Put a rule at another place among its account's rules: shown at
    /// once, then saved after the moves before it. A failure shows the
    /// error toast "Couldn't save the rule" (`saveRuleOrder`).
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - place: Its new place, 0 first.
    /// - Returns: The save; it does nothing when the rule stays where it is.
    @discardableResult
    func startMovingRule(_ ruleID: Int64, to place: Int) -> Task<Void, Never> {
        guard let accountID = rules.place(of: ruleID)?.accountID,
            let order = RuleOrder.moving(ruleID, to: place, in: rules.order(ofAccount: accountID))
        else {
            return Task {}
        }
        // Retry would put back an older order.
        forgetRefusedRuleOrder(ofAccount: accountID)
        return saveRuleOrder(order, ofAccount: accountID)
    }

    /// Save the order of an account's rules. A failure takes back what was
    /// not saved and shows the error toast "Couldn't save the rule", whose
    /// Retry saves the order asked for last, in every account the toast is about.
    ///
    /// - Parameters:
    ///   - order: The ids of its rules in the order asked for.
    ///   - accountID: The account.
    /// - Returns: The save.
    private func saveRuleOrder(_ order: [Int64], ofAccount accountID: Int64) -> Task<Void, Never> {
        rules.saveOrder(order, ofAccount: accountID) { [weak self] order in
            guard let self else {
                return
            }
            if errorToast != .mailRuleNotSaved {
                // Somebody closed the toast about these.
                rules.refusedOrders = [:]
            }
            rules.refusedOrders[accountID] = order
            showErrorToast(.mailRuleNotSaved) { [weak self] in
                await self?.saveRefusedRuleOrders()
            }
        }
    }

    /// Save the refused orders again, each with the rules its account has now.
    private func saveRefusedRuleOrders() async {
        let refused: [Int64: [Int64]] = rules.refusedOrders
        rules.refusedOrders = [:]
        var saves: [Task<Void, Never>] = []
        for (accountID, wanted) in refused.sorted(by: { $0.key < $1.key }) {
            let current: [Int64] = rules.order(ofAccount: accountID)
            let order: [Int64] = RuleOrder.applying(wanted, to: current)
            if order != current {
                saves.append(saveRuleOrder(order, ofAccount: accountID))
            }
        }
        for save in saves {
            await save.value
        }
    }

    /// Forget the order of an account that Retry would save, as there is a
    /// newer one or the account is gone; the toast goes when it is about nothing else.
    ///
    /// - Parameter accountID: The account.
    func forgetRefusedRuleOrder(ofAccount accountID: Int64) {
        let isKnown: Bool = rules.refusedOrders.removeValue(forKey: accountID) != nil
        if isKnown, rules.refusedOrders.isEmpty, errorToast == .mailRuleNotSaved {
            clearErrorToast()
        }
    }
}
