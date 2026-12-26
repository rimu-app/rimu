import RimuCore
import XCTest

@testable import RimuUI

/// Saving from the rule editor: one change of the store, and the list shows
/// it whether or not it can be read.
@MainActor
final class RuleSaveTests: XCTestCase {
    /// Edit a rule and save it in the other account.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - accountID: The other account.
    ///   - model: The app.
    /// - Returns: The task of the save.
    private func move(_ ruleID: Int64, to accountID: Int64, in model: AppModel) throws -> Task<Void, Never> {
        model.beginEditRule(ruleID)
        try XCTUnwrap(model.rules.editor).setAccount(accountID)
        return Task { await model.saveRuleEditor() }
    }

    /// Whatever the store refuses, Retry leaves the rule once, switched on and with its id.
    func testRetryMovesTheRuleOnce() async throws {
        let refusals: [(FakeRuleStore, Error?) -> Void] = [{ $0.failSave(with: $1) }, { $0.failDelete(with: $1) }]
        for refuse in refusals {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            refuse(service.ruleStore, RuleOrderFixtures.Refused())
            try await move(1, to: 2, in: model).value
            refuse(service.ruleStore, nil)
            await model.retryErrorToast()
            XCTAssertEqual(RuleOrderFixtures.stored(service), "BCDA")
            XCTAssertEqual(RuleOrderFixtures.shown(model), "BCDA")
            XCTAssertEqual(service.ruleStore.all.last?.id, 1)
            XCTAssertEqual(service.ruleStore.all.map(\.enabled), [true, true, true, true])
            XCTAssertNil(model.rules.editor)
            XCTAssertNil(model.errorToast)
        }
    }

    /// The list cannot be read after the save: it shows the rule where it is now.
    func testAMovedRuleIsShownWithoutReading() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        try await move(1, to: 2, in: model).value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCDA")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCDA")
        XCTAssertEqual(model.ruleRows.last?.rule.accountId, 2)
    }

    /// The move is asked for again from a row that still shows the old account.
    func testRepeatingTheMoveFromAnOldRow() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let old: [RuleInfo] = model.rules.rules
        try await move(1, to: 2, in: model).value
        model.rules.rules = old
        try await move(1, to: 2, in: model).value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCDA")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCDA")
    }

    /// A rule that is gone is not saved as another one.
    func testMovingARuleThatIsGone() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        _ = try service.removeRule(ruleId: 1)
        try await move(1, to: 2, in: model).value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCD")
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
    }

    /// A new rule and an edited one show without reading, too.
    func testSavedRulesAreShownWithoutReading() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        model.beginEditRule(2)
        var editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.name = "E"
        editor.setKind(.star, of: editor.actions[0].id)
        await model.saveRuleEditor()
        XCTAssertEqual(RuleOrderFixtures.shown(model), "AECD")
        XCTAssertEqual(model.ruleRows[1].rule.actions, [RuleActionInfo(kind: .star, mailboxId: nil)])

        model.beginAddRule()
        editor = try XCTUnwrap(model.rules.editor)
        editor.name = "N"
        editor.setText("example.com", of: editor.conditions[0].id)
        await model.saveRuleEditor()
        XCTAssertEqual(RuleOrderFixtures.shown(model), "AECND")
        XCTAssertEqual(RuleOrderFixtures.stored(service), "AECND")
    }

    /// A rule changes accounts after the moves that wait in either of them, and they stay.
    func testMovesWaitInEitherAccount() async throws {
        // The account with the move, the rule moved up there, and the order after both.
        let cases: [(accountID: Int64, ruleID: Int64, expected: String)] = [(1, 3, "CBDEA"), (2, 5, "BCEDA")]
        for (accountID, ruleID, expected) in cases {
            let (service, model) = try await RuleOrderFixtures.makeApp(second: "DE")
            let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: accountID)
            let order: Task<Void, Never> = model.startMovingRule(ruleID, by: .up)
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            let save: Task<Void, Never> = try move(1, to: 2, in: model)
            try await Task.sleep(for: .milliseconds(100))
            hold.release()
            await order.value
            await save.value
            XCTAssertEqual(RuleOrderFixtures.stored(service), expected)
            XCTAssertEqual(RuleOrderFixtures.shown(model), expected)
            XCTAssertNil(model.errorToast)
        }
    }
}
