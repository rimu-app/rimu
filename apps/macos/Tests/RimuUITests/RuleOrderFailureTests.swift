import RimuCore
import XCTest

@testable import RimuUI

/// Moves of rules in Settings › Rules that cannot be saved, or wait while
/// something else changes the rules: the list then shows the order the store
/// has, and Retry saves the one the user asked for last.
@MainActor
final class RuleOrderFailureTests: XCTestCase {
    /// Press Retry on the error toast.
    private func retry(_ model: AppModel) async throws {
        let retry: @MainActor () async -> Void = try XCTUnwrap(model.errorRetry)
        model.clearErrorToast()
        await retry()
    }

    /// Two moves are refused: both are taken back, also when the list cannot
    /// be read, and Retry makes both.
    func testRetryMakesEveryRefusedMove() async throws {
        for isReadable in [true, false] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
            if !isReadable {
                service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
            }
            let first: Task<Void, Never> = model.startMovingRule(1, by: .down)
            let second: Task<Void, Never> = model.startMovingRule(3, by: .up)
            XCTAssertEqual(RuleOrderFixtures.shown(model), "BCAD")
            await first.value
            await second.value
            XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD", "readable: \(isReadable)")
            XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
            service.ruleStore.failReorder(with: nil)
            service.failReads(of: [], with: nil)
            try await retry(model)
            XCTAssertEqual(RuleOrderFixtures.shown(model), "BCAD")
            XCTAssertEqual(RuleOrderFixtures.stored(service), "BCAD")
            XCTAssertNil(model.errorToast)
        }
    }

    /// The first of two moves is saved and the second refused: only that one is taken back.
    func testASavedMoveStays() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        let first: Task<Void, Never> = model.startMovingRule(1, by: .down)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let second: Task<Void, Never> = model.startMovingRule(3, by: .up)
        let store: FakeRuleStore = service.ruleStore
        store.beforeReorder { _ in store.failReorder(with: RuleOrderFixtures.Refused()) }
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        hold.release()
        await first.value
        await second.value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BACD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BACD")
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        store.beforeReorder { _ in store.failReorder(with: nil) }
        store.failReorder(with: nil)
        try await retry(model)
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCAD")
    }

    /// While a move waits, another rule is switched off, edited or removed: both changes stay.
    func testARuleChangedWhileAMoveWaits() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        let move: Task<Void, Never> = model.startMovingRule(1, by: .down)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        await model.setRuleEnabled(1, enabled: false)
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BACD")
        XCTAssertEqual(model.rules.rules.filter(\.enabled).map(\.id).sorted(), [2, 3, 4])
        model.beginEditRule(2)
        model.rules.editor?.name = "E"
        await model.saveRuleEditor()
        XCTAssertEqual(RuleOrderFixtures.shown(model), "EACD")
        await model.removeRule(3)
        XCTAssertEqual(RuleOrderFixtures.shown(model), "EAD")
        hold.release()
        await move.value
        XCTAssertEqual(RuleOrderFixtures.shown(model), "EAD")
        XCTAssertEqual(RuleOrderFixtures.stored(service), "EAD")
        XCTAssertEqual(service.ruleStore.all.map(\.enabled), [true, false, true])
        XCTAssertNil(model.errorToast)
    }

    /// A rule is removed after its move was refused: Retry has nothing to do and fails no more.
    func testRetryAfterTheRuleIsGone() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        await model.startMovingRule(3, to: 0).value
        let retry: @MainActor () async -> Void = try XCTUnwrap(model.errorRetry)
        service.ruleStore.failReorder(with: nil)
        await model.removeRule(3)
        await retry()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABD")
        XCTAssertNil(model.errorToast)
    }

    /// An account goes while a move of its rules waits, or was refused: nothing is said about it.
    func testAnAccountRemovedMeanwhile() async throws {
        for isRefused in [true, false] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
            if isRefused {
                hold.release()
                service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
            }
            let move: Task<Void, Never> = model.startMovingRule(1, by: .down)
            if isRefused {
                await move.value
                XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
            } else {
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            }
            try await model.removeAccount(1)
            hold.release()
            await move.value
            XCTAssertEqual(RuleOrderFixtures.shown(model), "D")
            XCTAssertNil(model.errorToast, "refused before: \(isRefused)")
        }
    }

    /// A move in one account does not wait for one in another, whose order stays as shown.
    func testTwoAccountsDoNotWaitForEachOther() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp(second: "DE")
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        let first: Task<Void, Never> = model.startMovingRule(1, by: .down)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        model.startMovingRule(4, by: .down)
        try await QuickReplyFixtures.waitUntil { RuleOrderFixtures.stored(service) == "ABCED" }
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BACED")
        hold.release()
        await first.value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BACED")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BACED")
    }

    /// Moves in two accounts are refused: Retry makes both, but not one whose toast was closed.
    func testRetryInTwoAccounts() async throws {
        for isClosed in [false, true] {
            let (service, model) = try await RuleOrderFixtures.makeApp(second: "DE")
            service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
            await model.startMovingRule(1, by: .down).value
            if isClosed {
                model.clearErrorToast()
            }
            await model.startMovingRule(4, by: .down).value
            XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCDE")
            service.ruleStore.failReorder(with: nil)
            try await retry(model)
            XCTAssertEqual(RuleOrderFixtures.stored(service), isClosed ? "ABCED" : "BACED")
            XCTAssertEqual(RuleOrderFixtures.shown(model), isClosed ? "ABCED" : "BACED")
            XCTAssertNil(model.errorToast)
        }
    }

    /// A move in one account leaves the Retry of another one's.
    func testAMoveElsewhereLeavesRetry() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp(second: "DE")
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        await model.startMovingRule(1, by: .down).value
        service.ruleStore.failReorder(with: nil)
        await model.startMovingRule(4, by: .down).value
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        try await retry(model)
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BACED")
        XCTAssertNil(model.errorToast)
    }
}
