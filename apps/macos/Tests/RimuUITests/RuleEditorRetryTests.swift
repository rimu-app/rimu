import RimuCore
import XCTest

@testable import RimuUI

/// Retry of "Couldn't save the rule" belongs to the editor whose save failed.
@MainActor
final class RuleEditorRetryTests: XCTestCase {
    /// Open the editor on rule A, have its save refused and let the store write again.
    ///
    /// - Returns: The fake and the model, with the toast.
    private func makeRefusedSave() async throws -> (FakeMailService, AppModel) {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        model.beginEditRule(1)
        try XCTUnwrap(model.rules.editor).name = "X"
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        await model.saveRuleEditor()
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        service.ruleStore.failSave(with: nil)
        return (service, model)
    }

    /// The editor is cancelled or another one takes its place: the toast
    /// goes, and its Retry saves nothing.
    func testAnotherEditorIsNotSaved() async throws {
        let replacements: [@MainActor (AppModel) -> Void] = [
            { $0.cancelRuleEditor() },
            { $0.cancelRuleEditor(); $0.beginEditRule(4) },
            { $0.beginEditRule(4) },
            { $0.beginAddRule() },
        ]
        for replace in replacements {
            let (service, model) = try await makeRefusedSave()
            let retry: @MainActor () async -> Void = try XCTUnwrap(model.errorRetry)
            replace(model)
            XCTAssertNil(model.errorToast)
            let editor: RuleEditorModel? = model.rules.editor
            editor?.name = "Y"
            if let first = editor?.conditions.first {
                editor?.setText("example.org", of: first.id)
            }
            await retry()
            XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
            XCTAssertTrue(model.rules.editor === editor, "it stays open")
        }
    }

    /// Save instead of Retry: the toast goes with the editor.
    func testSavingAgainRetiresTheToast() async throws {
        let (service, model) = try await makeRefusedSave()
        await model.saveRuleEditor()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "XBCD")
        XCTAssertNil(model.errorToast)
    }

    /// A save that is refused after its editor was closed says nothing.
    func testARefusalAfterCancelIsNotShown() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        let move: Task<Void, Never> = model.startMovingRule(3, by: .up)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        model.beginEditRule(1)
        let save: Task<Void, Never> = Task { await model.saveRuleEditor() }
        try await Task.sleep(for: .milliseconds(100))
        model.cancelRuleEditor()
        hold.release()
        await move.value
        await save.value
        XCTAssertNil(model.errorToast)
    }

    /// Cancel leaves the toast about moves that were refused, with its Retry.
    func testCancelKeepsTheToastAboutMoves() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        await model.startMovingRule(3, by: .up).value
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        model.beginEditRule(1)
        model.cancelRuleEditor()
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        service.ruleStore.failReorder(with: nil)
        await model.retryErrorToast()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ACBD")
    }
}
