import Foundation
import RimuCore

/// What is under way with the order of an account's rules.
struct RuleOrderState {
    /// The order the store had last, as far as is known; shown again when another cannot be saved.
    var confirmed: [Int64] = []
    /// The order asked for last.
    var wanted: [Int64] = []
    /// How often another order was asked for.
    var moves: Int = 0
    /// How many changes wait for their turn or are being made.
    var waiting: Int = 0
    /// How often a change began to wait or ended: a list read meanwhile may have either order.
    var changes: Int = 0
    /// The last change; the next one waits for it.
    var last: Task<Void, Never>?
}

/// Saving the order of an account's rules. The changes of one account are
/// made one after the other, and do not wait for those of another, except
/// one that is about both.
extension RulesModel {
    /// Make a change to the rules of an account, or of two, after the ones
    /// asked for before it, then read the list again unless another one still
    /// waits. It joins both lines in one step, so no two changes wait for each other.
    ///
    /// - Parameters:
    ///   - accountIDs: The accounts.
    ///   - change: Makes the change.
    /// - Returns: What `change` returned, once the list was read.
    func inTurn<T: Sendable>(
        ofAccounts accountIDs: Set<Int64>, _ change: @escaping @MainActor () async -> T
    ) -> Task<T, Never> {
        let previous: [Task<Void, Never>] = accountIDs.compactMap { orders[$0]?.last }
        for accountID in accountIDs {
            var state: RuleOrderState = orders[accountID] ?? RuleOrderState()
            if state.waiting == 0 {
                // Nothing is under way: what is shown is what the store has.
                state.confirmed = order(ofAccount: accountID)
            }
            state.waiting += 1
            state.changes += 1
            orders[accountID] = state
        }
        let task: Task<T, Never> = Task {
            for change in previous {
                await change.value
            }
            let result: T = await change()
            for accountID in accountIDs {
                orders[accountID]?.waiting -= 1
                orders[accountID]?.changes += 1
            }
            if accountIDs.allSatisfy({ orders[$0]?.waiting == 0 }) {
                await load()
            }
            return result
        }
        let last: Task<Void, Never> = Task { _ = await task.value }
        for accountID in accountIDs {
            orders[accountID]?.last = last
        }
        return task
    }

    /// Show an account's rules in a new order and save it in its turn. When
    /// that fails, the order the store has is shown again.
    ///
    /// - Parameters:
    ///   - wanted: The ids of its rules in the new order.
    ///   - accountID: The account.
    ///   - onFailure: Called with the order when it could not be saved, no
    ///     other was asked for since and the rules there are now can still take it.
    /// - Returns: The save.
    func saveOrder(
        _ wanted: [Int64], ofAccount accountID: Int64, onFailure: @escaping @MainActor ([Int64]) -> Void
    ) -> Task<Void, Never> {
        orders[accountID, default: RuleOrderState()].wanted = wanted
        orders[accountID]?.moves += 1
        let move: Int = orders[accountID]?.moves ?? 0
        let turn: Task<Bool, Never> = inTurn(ofAccounts: [accountID]) { [self] in
            await storeWantedOrder(ofAccount: accountID, move: move)
        }
        show(order: wanted)
        return Task {
            let isSaved: Bool = await turn.value
            let current: [Int64] = order(ofAccount: accountID)
            if !isSaved, orders[accountID]?.moves == move, RuleOrder.applying(wanted, to: current) != current {
                onFailure(wanted)
            }
        }
    }

    /// Save the order asked for last. When that fails and no other move
    /// follows, show the one the store has, which takes no reading.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - move: The number of the move this is for.
    /// - Returns: Whether it is saved.
    private func storeWantedOrder(ofAccount accountID: Int64, move: Int) async -> Bool {
        let wanted: [Int64] = orders[accountID]?.wanted ?? []
        let service: MailService = self.service
        do {
            let stored: [Int64] = try await Background.run {
                do {
                    return try Self.store(wanted, ofAccount: accountID, in: service)
                } catch RimuError.NotFound {
                    // A rule went away between reading and writing.
                    return try Self.store(wanted, ofAccount: accountID, in: service)
                }
            }
            orders[accountID]?.confirmed = stored
            return true
        } catch {
            if let state = orders[accountID], state.moves == move {
                show(order: RuleOrder.applying(state.confirmed, to: order(ofAccount: accountID)))
            }
            return false
        }
    }

    /// Put the rules an account has now into an order. Blocks on the store.
    ///
    /// - Parameters:
    ///   - wanted: The order, which may name rules that are gone and miss new ones.
    ///   - accountID: The account.
    ///   - service: The mail core.
    /// - Returns: The order stored.
    /// - Throws: The core's error; `RimuError.NotFound` when a rule went away meanwhile.
    nonisolated private static func store(
        _ wanted: [Int64], ofAccount accountID: Int64, in service: MailService
    ) throws -> [Int64] {
        let current: [Int64] = try service.rules(accountId: accountID).map(\.id)
        let order: [Int64] = RuleOrder.applying(wanted, to: current)
        if order != current {
            try service.reorderRules(accountId: accountID, order: order)
        }
        return order
    }
}
