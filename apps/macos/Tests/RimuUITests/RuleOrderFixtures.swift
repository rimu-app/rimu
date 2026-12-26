import Foundation
import RimuCore

@testable import RimuUI

/// Apps with rules over the fake core, for the tests of their order.
@MainActor
enum RuleOrderFixtures {
    /// An error of the core.
    struct Refused: Error {}

    /// A model with the rules A, B and C in account 1 and the ones asked for in account 2, ids from 1.
    ///
    /// - Parameter second: The names of account 2's rules, one letter each.
    /// - Returns: The fake and the model, the rules read.
    static func makeApp(second: String = "D") async throws -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "home@example.com", displayName: "Personal")
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        for name in "ABC" {
            _ = try service.createRule(draft: draft(String(name), accountID: 1))
        }
        for name in second {
            _ = try service.createRule(draft: draft(String(name), accountID: 2))
        }
        await model.rules.load()
        return (service, model)
    }

    /// A rule that can be saved.
    ///
    /// - Parameters:
    ///   - name: Its name.
    ///   - accountID: Its account.
    /// - Returns: The draft.
    static func draft(_ name: String, accountID: Int64) -> RuleDraftInfo {
        RuleDraftInfo(
            accountId: accountID, name: name, enabled: true, mode: .all,
            conditions: [RuleConditionInfo(field: .from, test: .contains, text: "example.com")],
            actions: [RuleActionInfo(kind: .skipInbox, mailboxId: nil)])
    }

    /// The names in the list.
    static func shown(_ model: AppModel) -> String {
        model.ruleRows.map(\.rule.name).joined()
    }

    /// The names in the store.
    static func stored(_ service: FakeMailService) -> String {
        service.ruleStore.all.map(\.name).joined()
    }

    /// Hold the next orders of an account before they are written.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - accountID: The account.
    /// - Returns: The held call, to be released.
    static func holdOrders(_ service: FakeMailService, ofAccount accountID: Int64) -> HeldCall {
        let hold: HeldCall = HeldCall()
        service.ruleStore.beforeReorder { if $0 == accountID { hold.wait() } }
        return hold
    }
}
