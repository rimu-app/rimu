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
    func chooseRuleMenu(_ move: RuleMove?) -> Task<Void, Never> {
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
    func startMovingRule(_ ruleID: Int64, by move: RuleMove) -> Task<Void, Never> {
        guard let place = rules.place(of: ruleID) else {
            return Task {}
        }
        return startMovingRule(ruleID, to: place.index + move.step)
    }

    /// Put a rule at another place among its account's rules: shown at
    /// once, then saved after the moves before it. A failure shows the
    /// error toast "Couldn't save the rule", whose Retry moves it again,
    /// unless a later move saved the account's whole order.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - place: Its new place, 0 first.
    /// - Returns: The save; it does nothing when the rule stays where it is.
    @discardableResult
    func startMovingRule(_ ruleID: Int64, to place: Int) -> Task<Void, Never> {
        guard let accountID = rules.place(of: ruleID)?.accountID else {
            return Task {}
        }
        let before: [Int64] = rules.order(ofAccount: accountID)
        guard let order = RuleOrder.moving(ruleID, to: place, in: before) else {
            return Task {}
        }
        if errorToast == .mailRuleNotSaved {
            // Its Retry would put back an older order.
            clearErrorToast()
        }
        rules.show(order: order)
        let service: MailService = self.service
        return rules.saveOrder(ofAccount: accountID, before: before) {
            try await Background.run { try service.reorderRules(accountId: accountID, order: order) }
        } onFailure: { [weak self] in
            self?.showErrorToast(.mailRuleNotSaved) { [weak self] in
                await self?.startMovingRule(ruleID, to: place).value
            }
        }
    }
}
