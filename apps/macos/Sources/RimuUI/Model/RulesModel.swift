import Foundation
import Observation
import RimuCore

/// A rule that was removed, with what bringing it back needs.
public struct RemovedRule: Equatable, Sendable {
    /// The rule as it was.
    public let rule: RuleInfo
    /// The ids of its account's rules in running order when it was removed, itself included.
    public let order: [Int64]
}

/// One row of Settings › Rules.
public struct RuleListRow: Identifiable, Equatable, Sendable {
    /// The rule.
    public let rule: RuleInfo
    /// Its account's sidebar position (picks its icon); `nil` for an account no longer there.
    public let accountIndex: Int?
    /// The line under its name ("From github.com · Label GitHub, skip Inbox").
    public let summary: String

    /// Identifies the row by its rule.
    public var id: Int64 {
        rule.id
    }
}

/// The mail rules for Settings › Rules, read from the core, and the open
/// rule editor.
@MainActor
@Observable
public final class RulesModel {
    /// Every account's rules, as the core lists them (by account, then position).
    /// Settable inside the module for development snapshots.
    public internal(set) var rules: [RuleInfo] = []
    /// The rule editor, while its dialog is open.
    public internal(set) var editor: RuleEditorModel?
    /// The row drawn as if the pointer were over it (development snapshots).
    public internal(set) var snapshotHoveredRuleID: Int64?

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the rules off the main thread; a failure keeps the old list.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        let service: MailService = self.service
        do {
            let loaded: [RuleInfo] = try await Background.run { try service.rules(accountId: nil) }
            rules = loaded
            return nil
        } catch {
            return error
        }
    }

    /// The rows of the list: all accounts' rules, by account in sidebar
    /// order (rules of an account no longer listed come last), then by position.
    ///
    /// - Parameters:
    ///   - accountOrder: The account ids in sidebar order.
    ///   - mailboxName: The name of a label or folder by mailbox id.
    /// - Returns: The rows.
    public func rows(accountOrder: [Int64], mailboxName: (Int64) -> String?) -> [RuleListRow] {
        /// An account's place in the list.
        func place(_ accountID: Int64) -> Int {
            accountOrder.firstIndex(of: accountID) ?? accountOrder.count
        }
        return rules
            .sorted { first, second in
                let (a, b): (Int, Int) = (place(first.accountId), place(second.accountId))
                if a != b {
                    return a < b
                }
                if first.accountId != second.accountId {
                    return first.accountId < second.accountId
                }
                return first.position != second.position ? first.position < second.position : first.id < second.id
            }
            .map { rule in
                RuleListRow(
                    rule: rule, accountIndex: accountOrder.firstIndex(of: rule.accountId),
                    summary: RuleSummary.text(of: rule, mailboxName: mailboxName))
            }
    }
}
