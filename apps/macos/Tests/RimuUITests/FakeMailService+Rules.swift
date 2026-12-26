import Foundation
import RimuCore
import RimuUI

/// The mail rules of the in-memory `MailService`: stored rules with the
/// core's positions, scripted counts and runs, and a record of the calls.
final class FakeRuleStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The stored rules.
    private var stored: [RuleInfo] = []
    /// The next rule id.
    private var nextID: Int64 = 1
    /// The error `createRule`, `restoreRule` and `updateRule` throw, if set.
    private var saveError: Error?
    /// The error `removeRule` throws, if set.
    private var deleteError: Error?
    /// The error `reorderRules` throws, if set.
    private var reorderError: Error?
    /// Runs before an order is stored, with its account.
    private var reorderHook: (@Sendable (Int64) -> Void)?
    /// Runs before a rule is stored with `createRule` or `updateRule`.
    private var saveHook: (@Sendable () -> Void)?
    /// Runs before a rule is applied to the Inbox, with its id.
    private var applyHook: (@Sendable (Int64) -> Void)?
    /// How often an order was stored.
    private var reordered: Int = 0
    /// What `countMatchingInInbox` returns.
    private var count: UInt32 = 0
    /// What `applyRuleToInbox` returns, by rule id.
    private var runs: [Int64: [RuleRun]] = [:]
    /// The error `applyRuleToInbox` throws, if set.
    private var applyError: Error?
    /// The drafts passed to `countMatchingInInbox`, in order.
    private var counted: [RuleDraftInfo] = []
    /// The rules `applyRuleToInbox` ran, as they were stored then, in order.
    private var applied: [RuleInfo] = []
    /// How many calls ran on the main thread.
    private var mainThread: Int = 0

    /// Run work under the lock, noting a call made on the main thread.
    ///
    /// - Parameter body: The work.
    /// - Returns: What it returned.
    /// - Throws: What it threw.
    private func call<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock {
            if Thread.isMainThread {
                mainThread += 1
            }
            return try body()
        }
    }

    /// The stored rules, by account and position.
    var all: [RuleInfo] {
        lock.withLock { sorted(stored) }
    }

    /// The drafts counted so far.
    var countedDrafts: [RuleDraftInfo] {
        lock.withLock { counted }
    }

    /// The rules applied to the Inbox so far; one that was not stored has no entry.
    var appliedRules: [Int64] {
        applications.map(\.id)
    }

    /// The rules applied to the Inbox so far, as they were stored then.
    var applications: [RuleInfo] {
        lock.withLock { applied }
    }

    /// How many calls ran on the main thread.
    var mainThreadCalls: Int {
        lock.withLock { mainThread }
    }

    /// Make saving a rule fail (or work again).
    ///
    /// - Parameter error: The error, or `nil`.
    func failSave(with error: Error?) {
        lock.withLock { saveError = error }
    }

    /// Make deleting a rule fail (or work again).
    ///
    /// - Parameter error: The error, or `nil`.
    func failDelete(with error: Error?) {
        lock.withLock { deleteError = error }
    }

    /// How often an order was stored.
    var reorders: Int {
        lock.withLock { reordered }
    }

    /// Make storing an order fail (or work again).
    ///
    /// - Parameter error: The error, or `nil`.
    func failReorder(with error: Error?) {
        lock.withLock { reorderError = error }
    }

    /// Do something before every order that is stored, on the calling thread.
    ///
    /// - Parameter hook: Called with the account.
    func beforeReorder(_ hook: @escaping @Sendable (Int64) -> Void) {
        lock.withLock { reorderHook = hook }
    }

    /// Do something before every rule that is created or updated, on the calling thread.
    ///
    /// - Parameter hook: The work.
    func beforeSave(_ hook: @escaping @Sendable () -> Void) {
        lock.withLock { saveHook = hook }
    }

    /// Do something before every rule that is applied to the Inbox, on the calling thread.
    ///
    /// - Parameter hook: Called with the rule's id.
    func beforeApply(_ hook: @escaping @Sendable (Int64) -> Void) {
        lock.withLock { applyHook = hook }
    }

    /// Forget an account's rules, as the core does with the account.
    ///
    /// - Parameter accountID: The account.
    func removeAccount(_ accountID: Int64) {
        lock.withLock { stored.removeAll { $0.accountId == accountID } }
    }

    /// Make "apply to Inbox" fail (or work again).
    ///
    /// - Parameter error: The error, or `nil`.
    func failApply(with error: Error?) {
        lock.withLock { applyError = error }
    }

    /// Set what the count returns.
    ///
    /// - Parameter count: The conversations.
    func setCount(_ count: UInt32) {
        lock.withLock { self.count = count }
    }

    /// Set what applying a rule returns.
    ///
    /// - Parameters:
    ///   - runs: The report.
    ///   - ruleID: The rule.
    func setRuns(_ runs: [RuleRun], for ruleID: Int64) {
        lock.withLock { self.runs[ruleID] = runs }
    }

    /// Rules by account, then position.
    ///
    /// - Parameter rules: The rules.
    /// - Returns: Them in the core's order.
    private func sorted(_ rules: [RuleInfo]) -> [RuleInfo] {
        rules.sorted { $0.accountId != $1.accountId ? $0.accountId < $1.accountId : $0.position < $1.position }
    }

    /// See `RulesService.rules(accountId:)`.
    ///
    /// - Returns: The rules in running order.
    func rules(accountId: Int64?) -> [RuleInfo] {
        call { sorted(stored.filter { accountId == nil || $0.accountId == accountId }) }
    }

    /// See `RulesService.createRule(draft:)`.
    ///
    /// - Returns: The new id.
    func create(_ draft: RuleDraftInfo) throws -> Int64 {
        lock.withLock { saveHook }?()
        return try call {
            if let saveError {
                throw saveError
            }
            let id: Int64 = nextID
            nextID += 1
            let last: Int64 = stored.filter { $0.accountId == draft.accountId }.map(\.position).max() ?? 0
            stored.append(
                RuleInfo(
                    id: id, accountId: draft.accountId, name: draft.name, enabled: draft.enabled, mode: draft.mode,
                    position: last + 1, conditions: draft.conditions, actions: draft.actions))
            return id
        }
    }

    /// See `RulesService.restoreRule(ruleId:draft:before:)`.
    ///
    /// - Returns: The account's rules in running order.
    func restore(_ ruleID: Int64, _ draft: RuleDraftInfo, before: [Int64]) throws -> [Int64] {
        try call {
            if let saveError {
                throw saveError
            }
            var order: [RuleInfo] = sorted(stored.filter { $0.accountId == draft.accountId })
            if !order.contains(where: { $0.id == ruleID }) {
                let previous: Int? = before.reversed().lazy.compactMap { id in order.firstIndex { $0.id == id } }.first
                order.insert(
                    RuleInfo(
                        id: ruleID, accountId: draft.accountId, name: draft.name, enabled: draft.enabled, mode: draft.mode,
                        position: 0, conditions: draft.conditions, actions: draft.actions),
                    at: previous.map { $0 + 1 } ?? 0)
                for place in order.indices {
                    order[place].position = Int64(place + 1)
                }
                stored = stored.filter { $0.accountId != draft.accountId } + order
            }
            return order.map(\.id)
        }
    }

    /// See `RulesService.updateRule(ruleId:draft:)`.
    func update(_ ruleID: Int64, _ draft: RuleDraftInfo) throws {
        lock.withLock { saveHook }?()
        try call {
            if let saveError {
                throw saveError
            }
            guard let index = stored.firstIndex(where: { $0.id == ruleID }) else {
                throw RuleError.NotFound(message: "rule")
            }
            if stored[index].accountId != draft.accountId {
                stored[index].position = (stored.filter { $0.accountId == draft.accountId }.map(\.position).max() ?? 0) + 1
                stored[index].accountId = draft.accountId
            }
            stored[index].name = draft.name
            stored[index].enabled = draft.enabled
            stored[index].mode = draft.mode
            stored[index].conditions = draft.conditions
            stored[index].actions = draft.actions
        }
    }

    /// See `RulesService.removeRule(ruleId:)`.
    ///
    /// - Returns: The rule as it was; `nil` when there was none.
    func remove(_ ruleID: Int64) throws -> RemovedRule? {
        try call {
            if let deleteError {
                throw deleteError
            }
            guard let rule = stored.first(where: { $0.id == ruleID }) else {
                return nil
            }
            let order: [Int64] = sorted(stored.filter { $0.accountId == rule.accountId }).map(\.id)
            stored.removeAll { $0.id == ruleID }
            return RemovedRule(rule: rule, before: Array(order.prefix { $0 != ruleID }))
        }
    }

    /// See `RulesService.setRuleEnabled(ruleId:enabled:)`.
    func setEnabled(_ ruleID: Int64, _ enabled: Bool) throws {
        try call {
            guard let index = stored.firstIndex(where: { $0.id == ruleID }) else {
                throw RimuError.NotFound(message: "rule")
            }
            stored[index].enabled = enabled
        }
    }

    /// See `RulesService.reorderRules(accountId:order:)`.
    func reorder(_ accountID: Int64, _ order: [Int64]) throws {
        lock.withLock { reorderHook }?(accountID)
        try call {
            if let reorderError {
                throw reorderError
            }
            let current: [Int64] = sorted(stored.filter { $0.accountId == accountID }).map(\.id)
            guard order.allSatisfy(current.contains) else {
                throw RimuError.NotFound(message: "rule")
            }
            reordered += 1
            let wanted: [Int64] = order + current.filter { !order.contains($0) }
            for (place, id) in wanted.enumerated() {
                if let index = stored.firstIndex(where: { $0.id == id }) {
                    stored[index].position = Int64(place + 1)
                }
            }
        }
    }

    /// See `RulesService.countMatchingInInbox(draft:)`.
    ///
    /// - Returns: The scripted count.
    func countMatching(_ draft: RuleDraftInfo) -> UInt32 {
        call {
            counted.append(draft)
            return count
        }
    }

    /// See `RulesService.applyRuleToInbox(ruleId:)`.
    ///
    /// - Returns: The scripted report.
    /// - Throws: The scripted error; `RimuError.NotFound` for a rule that is not stored.
    func apply(_ ruleID: Int64) throws -> [RuleRun] {
        lock.withLock { applyHook }?(ruleID)
        return try call {
            if let applyError {
                throw applyError
            }
            guard let rule = stored.first(where: { $0.id == ruleID }) else {
                throw RimuError.NotFound(message: "rule")
            }
            applied.append(rule)
            return runs[ruleID] ?? []
        }
    }
}

/// The mail rules of the fake: each call goes to its `ruleStore`.
extension FakeMailService {
    /// See `RulesService.rules(accountId:)`.
    ///
    /// - Returns: The rules in running order.
    func rules(accountId: Int64?) throws -> [RuleInfo] {
        if accountId == nil {
            try refuseRead("rules")
        }
        return ruleStore.rules(accountId: accountId)
    }

    /// See `RulesService.createRule(draft:)`.
    ///
    /// - Returns: The new id.
    func createRule(draft: RuleDraftInfo) throws -> Int64 {
        try ruleStore.create(draft)
    }

    /// See `RulesService.restoreRule(ruleId:draft:before:)`.
    ///
    /// - Returns: The account's rules in running order.
    func restoreRule(ruleId: Int64, draft: RuleDraftInfo, before: [Int64]) throws -> [Int64] {
        try ruleStore.restore(ruleId, draft, before: before)
    }

    /// See `RulesService.updateRule(ruleId:draft:)`.
    func updateRule(ruleId: Int64, draft: RuleDraftInfo) throws {
        try ruleStore.update(ruleId, draft)
    }

    /// See `RulesService.removeRule(ruleId:)`.
    ///
    /// - Returns: The rule as it was; `nil` when there was none.
    func removeRule(ruleId: Int64) throws -> RemovedRule? {
        try ruleStore.remove(ruleId)
    }

    /// See `RulesService.setRuleEnabled(ruleId:enabled:)`.
    func setRuleEnabled(ruleId: Int64, enabled: Bool) throws {
        try ruleStore.setEnabled(ruleId, enabled)
    }

    /// See `RulesService.reorderRules(accountId:order:)`.
    func reorderRules(accountId: Int64, order: [Int64]) throws {
        try ruleStore.reorder(accountId, order)
    }

    /// See `RulesService.countMatchingInInbox(draft:)`.
    ///
    /// - Returns: The scripted count.
    func countMatchingInInbox(draft: RuleDraftInfo) throws -> UInt32 {
        ruleStore.countMatching(draft)
    }

    /// See `RulesService.applyRuleToInbox(ruleId:)`.
    ///
    /// - Returns: The scripted report.
    func applyRuleToInbox(ruleId: Int64) throws -> [RuleRun] {
        try ruleStore.apply(ruleId)
    }
}
