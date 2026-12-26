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
    @ObservationIgnored private let service: MailService
    /// The last save of an order; the next one waits for it.
    @ObservationIgnored private var orderSave: Task<Void, Never>?
    /// How many orders are shown and not saved yet.
    @ObservationIgnored private var unsavedOrders: Int = 0
    /// How often an order was changed, by account.
    @ObservationIgnored private var orderChanges: [Int64: Int] = [:]

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the rules off the main thread; a failure keeps the old list.
    /// What was read is dropped when an order was changed meanwhile: the
    /// list is read again once that is saved.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        let service: MailService = self.service
        let changes: [Int64: Int] = orderChanges
        do {
            let loaded: [RuleInfo] = try await Background.run { try service.rules(accountId: nil) }
            if unsavedOrders == 0 && changes == orderChanges {
                rules = loaded
            }
            return nil
        } catch {
            return error
        }
    }

    /// Save an account's new order after the ones changed before it, then
    /// read the list again unless another order still waits.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - before: The order it had, shown again when the save fails.
    ///   - save: Stores the order.
    ///   - onFailure: Called when it could not be stored and no later order of the account replaces it.
    /// - Returns: The save.
    func saveOrder(
        ofAccount accountID: Int64, before: [Int64], _ save: @escaping @MainActor () async throws -> Void,
        onFailure: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        let previous: Task<Void, Never>? = orderSave
        let change: Int = orderChanges[accountID, default: 0] + 1
        orderChanges[accountID] = change
        unsavedOrders += 1
        let task: Task<Void, Never> = Task {
            await previous?.value
            var failed: Bool = false
            do {
                try await save()
            } catch {
                failed = orderChanges[accountID] == change
            }
            if failed {
                show(order: before)
            }
            unsavedOrders -= 1
            if unsavedOrders == 0 {
                await load()
            }
            if failed && orderChanges[accountID] == change {
                // Not while the list was read: a later order replaces this one.
                onFailure()
            }
        }
        orderSave = task
        return task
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
