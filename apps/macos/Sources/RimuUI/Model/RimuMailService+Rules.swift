import Foundation
import RimuCore

/// Mail rules: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.rules(accountId:)`.
    ///
    /// - Parameter accountId: An account, or `nil` for all rules.
    /// - Returns: The rules in running order.
    public func rules(accountId: Int64?) throws -> [RuleInfo] {
        try core.rules(accountId: accountId)
    }

    /// Forwards to `Rimu.createRule(draft:)`.
    ///
    /// - Parameter draft: The rule.
    /// - Returns: Its id.
    public func createRule(draft: RuleDraftInfo) throws -> Int64 {
        try core.createRule(draft: draft)
    }

    /// Forwards to `Rimu.restoreRule(ruleId:draft:before:)`.
    ///
    /// - Parameters:
    ///   - ruleId: The id it had.
    ///   - draft: Its content.
    ///   - before: The rules that ran before it.
    /// - Returns: The account's rules in running order.
    public func restoreRule(ruleId: Int64, draft: RuleDraftInfo, before: [Int64]) throws -> [Int64] {
        try core.restoreRule(ruleId: ruleId, draft: draft, before: before)
    }

    /// Forwards to `Rimu.updateRule(ruleId:draft:)`.
    ///
    /// - Parameters:
    ///   - ruleId: The rule.
    ///   - draft: The new content.
    public func updateRule(ruleId: Int64, draft: RuleDraftInfo) throws {
        try core.updateRule(ruleId: ruleId, draft: draft)
    }

    /// Forwards to `Rimu.removeRule(ruleId:)`.
    ///
    /// - Parameter ruleId: The rule.
    /// - Returns: The rule as it was stored; `nil` when there was none.
    public func removeRule(ruleId: Int64) throws -> RemovedRule? {
        try core.removeRule(ruleId: ruleId)
    }

    /// Forwards to `Rimu.setRuleEnabled(ruleId:enabled:)`.
    ///
    /// - Parameters:
    ///   - ruleId: The rule.
    ///   - enabled: The new state.
    public func setRuleEnabled(ruleId: Int64, enabled: Bool) throws {
        try core.setRuleEnabled(ruleId: ruleId, enabled: enabled)
    }

    /// Forwards to `Rimu.reorderRules(accountId:order:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - order: Its rule ids in the wanted order.
    public func reorderRules(accountId: Int64, order: [Int64]) throws {
        try core.reorderRules(accountId: accountId, order: order)
    }

    /// Forwards to `Rimu.countMatchingInInbox(draft:)`.
    ///
    /// - Parameter draft: The rule being edited.
    /// - Returns: The conversations it would match.
    public func countMatchingInInbox(draft: RuleDraftInfo) throws -> UInt32 {
        try core.countMatchingInInbox(draft: draft)
    }

    /// Forwards to `Rimu.applyRuleToInbox(ruleId:)`.
    ///
    /// - Parameter ruleId: The rule.
    /// - Returns: What it did.
    public func applyRuleToInbox(ruleId: Int64) throws -> [RuleRun] {
        try core.applyRuleToInbox(ruleId: ruleId)
    }
}
