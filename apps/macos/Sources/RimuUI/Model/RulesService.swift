import Foundation
import RimuCore

/// The mail rules of the core, as the app uses them (part of `MailService`).
///
/// Every call blocks on the store; call them off the main thread.
public protocol RulesService: AnyObject, Sendable {
    /// The stored rules in the order they run.
    ///
    /// - Parameter accountId: An account, or `nil` for every account's rules, grouped by account.
    /// - Returns: The rules by position.
    /// - Throws: `RimuError` when the store fails.
    func rules(accountId: Int64?) throws -> [RuleInfo]

    /// Save a new rule; it runs after the account's other rules.
    ///
    /// - Parameter draft: The rule.
    /// - Returns: Its id.
    /// - Throws: `RuleError.Invalid` with the reason when it cannot be saved as it is.
    func createRule(draft: RuleDraftInfo) throws -> Int64

    /// Bring a deleted rule back, with its id and after the nearest rule that
    /// ran before it and is still there; all of it or nothing.
    ///
    /// - Parameters:
    ///   - ruleId: The id it had. A rule that is there already stays as it is.
    ///   - draft: Its content.
    ///   - before: The ids of the rules that ran before it, in running order.
    /// - Returns: The ids of the account's rules in running order.
    /// - Throws: `RuleError.Invalid` with the reason when it cannot be saved as it is.
    func restoreRule(ruleId: Int64, draft: RuleDraftInfo, before: [Int64]) throws -> [Int64]

    /// Replace a rule's content and account; it keeps its id and place, or
    /// runs after the other account's rules when it changes accounts.
    ///
    /// - Parameters:
    ///   - ruleId: The rule.
    ///   - draft: The new content.
    /// - Throws: `RuleError.Invalid` with the reason, or `RuleError.NotFound`.
    func updateRule(ruleId: Int64, draft: RuleDraftInfo) throws

    /// Delete a rule and say what was deleted, for `restoreRule(ruleId:draft:before:)`.
    ///
    /// - Parameter ruleId: The rule.
    /// - Returns: The rule as it was stored and where it ran; `nil` when there was none.
    /// - Throws: `RimuError` when the store fails.
    func removeRule(ruleId: Int64) throws -> RemovedRule?

    /// Switch a rule on or off.
    ///
    /// - Parameters:
    ///   - ruleId: The rule.
    ///   - enabled: The new state.
    /// - Throws: `RimuError.NotFound` for an unknown rule.
    func setRuleEnabled(ruleId: Int64, enabled: Bool) throws

    /// Put an account's rules in a new running order.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - order: Its rule ids in the wanted order; rules left out follow in their old order.
    /// - Throws: `RimuError.NotFound` when an id is not a rule of that account.
    func reorderRules(accountId: Int64, order: [Int64]) throws

    /// How many conversations in the account's Inbox a rule would match.
    /// Slow in a large Inbox when a condition is about recipients or the body.
    ///
    /// - Parameter draft: The rule being edited; only its account, mode and conditions count.
    /// - Returns: The count.
    /// - Throws: `RuleError.Invalid` when the conditions are incomplete.
    func countMatchingInInbox(draft: RuleDraftInfo) throws -> UInt32

    /// Run one rule on every message now in its account's Inbox. Its actions
    /// show at once and are queued for the server (deliver afterwards).
    ///
    /// - Parameter ruleId: The rule; it runs whether or not it is switched on.
    /// - Returns: What it did; empty when nothing matched.
    /// - Throws: `RimuError.NotFound` for an unknown rule.
    func applyRuleToInbox(ruleId: Int64) throws -> [RuleRun]
}
