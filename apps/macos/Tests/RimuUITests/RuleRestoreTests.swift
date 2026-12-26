import RimuCore
import XCTest

@testable import RimuUI

/// Undo of a removed rule in Settings › Rules: it is back at its place, or not at all.
@MainActor
final class RuleRestoreTests: XCTestCase {
    /// Undo cannot bring the rule back: nothing of it is left, and the next Undo brings it back once.
    func testARefusedUndoCanBeTriedAgain() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCD")
        XCTAssertEqual(model.notice?.hasPrefix("Could not bring the rule back"), true)
        service.ruleStore.failReorder(with: nil)
        service.ruleStore.failSave(with: nil)
        await model.startUndo().value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
        await model.startUndo().value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD", "once")
    }

    /// Only the order cannot be stored: that does not leave the rule at the end.
    func testUndoWhileOrdersAreRefused() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        service.ruleStore.failReorder(with: nil)
        await model.startUndo().value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
    }

    /// A rule that cannot be saved any more, as its folder is gone, is not tried again.
    func testARuleThatCannotBeSavedIsNotTriedAgain() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failSave(with: RuleError.Invalid(problem: .noMailbox(index: 0), message: "no folder"))
        await model.undoFromBar()
        XCTAssertEqual(model.notice?.hasPrefix("Could not bring the rule back"), true)
        XCTAssertNil(model.undo.newest)
    }

    /// The list cannot be read: the rule is back, so it is shown and nothing is said.
    func testTheRuleIsShownWithoutReading() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(2)
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
        XCTAssertNil(model.notice)
    }

    /// Two neighbours come back, the last removed first, each to its place.
    func testTwoRemovedRules() async throws {
        for ids in [[1, 2], [2, 1]] as [[Int64]] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            await model.removeRule(ids[0])
            await model.removeRule(ids[1])
            await model.startUndo().value
            await model.startUndo().value
            XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD", "removed: \(ids)")
        }
    }
}
