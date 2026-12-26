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
    /// The rule being dragged to another place, if any.
    public internal(set) var drag: RuleDrag?
    /// The open right-click menu, if any.
    public internal(set) var menu: RuleMenuState?

    /// The mail core.
    @ObservationIgnored let service: MailService
    /// What is under way with the order of each account's rules.
    @ObservationIgnored var orders: [Int64: RuleOrderState] = [:]
    /// The orders the error toast's Retry saves, by account.
    @ObservationIgnored var refusedOrders: [Int64: [Int64]] = [:]
    /// How many times the list was read, or began to be.
    @ObservationIgnored private var reads: Int = 0
    /// Which of those reads gave the list shown.
    @ObservationIgnored private var shownRead: Int = 0

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the rules off the main thread; a failure keeps the old list, and
    /// so does an answer that comes after a later one. An account whose order
    /// was changed meanwhile keeps the order shown: what was read may be older.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        let service: MailService = self.service
        let changes: [Int64: Int] = orders.mapValues(\.changes)
        reads += 1
        let read: Int = reads
        do {
            let loaded: [RuleInfo] = try await Background.run { try service.rules(accountId: nil) }
            guard read > shownRead else {
                return nil
            }
            shownRead = read
            let kept: [(accountID: Int64, order: [Int64])] = orders
                .filter { $0.value.waiting > 0 || $0.value.changes != changes[$0.key] }
                .map { ($0.key, order(ofAccount: $0.key)) }
            rules = loaded
            for (accountID, shown) in kept {
                show(order: RuleOrder.applying(shown, to: order(ofAccount: accountID)))
            }
            return nil
        } catch {
            return error
        }
    }

    /// Drop what reads under way will give: the list shown is newer.
    func forgetOlderReads() {
        shownRead = reads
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
