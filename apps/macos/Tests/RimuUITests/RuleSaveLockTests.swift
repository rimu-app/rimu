import RimuCore
import XCTest

@testable import RimuUI

/// Save in the rule editor acts on what it showed then: nothing changes that
/// until it is stored, and what runs on the Inbox is the rule it stored.
@MainActor
final class RuleSaveLockTests: XCTestCase {
    /// Edit rule A to one action and press Save while an order of its account is being written.
    ///
    /// - Parameters:
    ///   - kind: The action.
    ///   - applies: Whether to run it on the Inbox.
    /// - Returns: The fake, the model, the editor, the held order and the save.
    private func makeWaitingSave(
        _ kind: RuleActionKind, applies: Bool
    ) async throws -> (FakeMailService, AppModel, RuleEditorModel, HeldCall, Task<Void, Never>) {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        model.startMovingRule(3, by: .up)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let (editor, save) = try startSave(kind, applies: applies, in: model)
        try await QuickReplyFixtures.waitUntil { editor.isSaving }
        return (service, model, editor, hold, save)
    }

    /// Edit rule A to one action and press Save.
    ///
    /// - Parameters:
    ///   - kind: The action.
    ///   - applies: Whether to run it on the Inbox.
    ///   - model: The app.
    /// - Returns: The editor and the save.
    private func startSave(
        _ kind: RuleActionKind, applies: Bool, in model: AppModel
    ) throws -> (RuleEditorModel, Task<Void, Never>) {
        model.beginEditRule(1)
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.setKind(kind, of: editor.actions[0].id)
        editor.appliesToInbox = applies
        return (editor, Task { await model.saveRuleEditor() })
    }

    /// The first action a rule has in the store.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - service: The fake.
    /// - Returns: The action; `nil` when there is no such rule.
    private func storedAction(of ruleID: Int64, in service: FakeMailService) -> RuleActionKind? {
        service.ruleStore.all.first { $0.id == ruleID }?.actions.first?.kind
    }

    /// While the save waits, no control changes the rule or whether it runs on the Inbox.
    func testTheEditorIsLockedWhileItSaves() async throws {
        let (service, model, editor, hold, save) = try await makeWaitingSave(.moveToTrash, applies: false)
        let draft: RuleDraftInfo = editor.draft
        editor.name = "Z"
        editor.appliesToInbox = true
        editor.setAccount(2)
        editor.setMode(.any)
        editor.setField(.subject, of: editor.conditions[0].id)
        editor.setTest(.doesNotContain, of: editor.conditions[0].id)
        editor.setText("example.org", of: editor.conditions[0].id)
        editor.addCondition()
        editor.removeCondition(editor.conditions[0].id)
        editor.setKind(.star, of: editor.actions[0].id)
        editor.addAction()
        editor.removeAction(editor.actions[0].id)
        editor.toggleMenu(.mode)
        XCTAssertNil(editor.openMenu)
        XCTAssertEqual(editor.draft, draft)
        XCTAssertFalse(editor.appliesToInbox)
        hold.release()
        await save.value
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(storedAction(of: 1, in: service), .moveToTrash)
        XCTAssertEqual(service.ruleStore.appliedRules, [])
        XCTAssertNil(model.rules.editor)
    }

    /// A menu that is open when Save is given closes with it.
    func testSaveClosesTheOpenMenu() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = HeldCall()
        service.ruleStore.beforeSave { hold.wait() }
        model.beginEditRule(1)
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.toggleMenu(.action(editor.actions[0].id))
        let save: Task<Void, Never> = Task { await model.saveRuleEditor() }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        XCTAssertNil(editor.openMenu)
        hold.release()
        await save.value
    }

    /// Save given again while it waits makes one rule.
    func testANewRuleIsSavedOnce() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = HeldCall()
        service.ruleStore.beforeSave { hold.wait() }
        model.beginAddRule()
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.name = "N"
        editor.setText("example.com", of: editor.conditions[0].id)
        let save: Task<Void, Never> = Task { await model.saveRuleEditor() }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        await model.saveRuleEditor()
        hold.release()
        await save.value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCND")
    }

    /// After a refusal the editor takes changes again, and Retry saves them.
    func testARefusedSaveUnlocksTheEditor() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        let (editor, save) = try startSave(.moveToTrash, applies: true, in: model)
        await save.value
        XCTAssertEqual(service.ruleStore.appliedRules, [])
        editor.setKind(.star, of: editor.actions[0].id)
        editor.appliesToInbox = false
        service.ruleStore.failSave(with: nil)
        await model.retryErrorToast()
        XCTAssertEqual(storedAction(of: 1, in: service), .star)
        XCTAssertEqual(service.ruleStore.appliedRules, [])
    }

    /// Cancel while the save waits for its turn: nothing is stored and nothing runs.
    func testCancelBeforeTheSaveBegins() async throws {
        let (service, model, _, hold, save) = try await makeWaitingSave(.moveToTrash, applies: true)
        model.cancelRuleEditor()
        hold.release()
        await save.value
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(storedAction(of: 1, in: service), .skipInbox)
        XCTAssertEqual(service.ruleStore.appliedRules, [])
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ACBD")
        XCTAssertNil(model.errorToast)
    }

    /// Cancel while the rule is being stored: the list shows what was stored, and nothing runs.
    func testCancelWhileTheRuleIsStored() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = HeldCall()
        service.ruleStore.beforeSave { hold.wait() }
        let (_, save) = try startSave(.moveToTrash, applies: true, in: model)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        model.cancelRuleEditor()
        hold.release()
        await save.value
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(storedAction(of: 1, in: service), .moveToTrash)
        XCTAssertEqual(model.rules.rules.first?.actions.first?.kind, .moveToTrash)
        XCTAssertEqual(service.ruleStore.appliedRules, [])
    }

    /// The rule is edited again, or removed, before its run began: the run
    /// has the rule as this save stored it, and the editor did not wait for it.
    func testTheRunComesBeforeLaterChanges() async throws {
        let changes: [@MainActor (AppModel) throws -> Task<Void, Never>] = [
            { try self.startSave(.moveToTrash, applies: false, in: $0).1 },
            { model in Task { await model.removeRule(1) } },
        ]
        for change in changes {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            let hold: HeldCall = HeldCall()
            service.ruleStore.beforeApply { _ in hold.wait() }
            let (editor, save) = try startSave(.star, applies: true, in: model)
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            XCTAssertFalse(model.rules.editor === editor, "closed once the rule is stored")
            let later: Task<Void, Never> = try change(model)
            try await Task.sleep(for: .milliseconds(100))
            hold.release()
            await save.value
            await later.value
            try await QuickReplyFixtures.waitUntil { !service.ruleStore.applications.isEmpty }
            XCTAssertEqual(service.ruleStore.applications.map { $0.actions.map(\.kind) }, [[.star]])
            XCTAssertNotEqual(storedAction(of: 1, in: service), .star)
        }
    }

    // MARK: The dialog

    /// Typing into the dialog's fields while it saves changes nothing, on
    /// screen either, and works again in the same field after a refusal.
    func testTypingWhileItSaves() async throws {
        for (place, texts) in [(0, ["A", "Q", "QX"]), (1, ["example.com", "Q", "QX"])] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            let hold: HeldCall = HeldCall()
            service.ruleStore.beforeSave { hold.wait() }
            service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
            model.beginEditRule(1)
            let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
            let fields: TextFieldsWindow = try await TextFieldsWindow(RuleEditorDialog(model: model, editor: editor))
            defer { fields.close() }
            XCTAssertEqual(fields.texts, ["A", "example.com"])
            XCTAssertEqual(fields.texts[place], texts[0])
            try await fields.type("Q", into: place)
            XCTAssertEqual(fields.texts[place], texts[1])
            let draft: RuleDraftInfo = editor.draft
            let save: Task<Void, Never> = Task { await model.saveRuleEditor() }
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            try await fields.type("W")
            XCTAssertEqual(fields.texts[place], texts[1])
            XCTAssertEqual(editor.draft, draft)
            hold.release()
            await save.value
            try await fields.type("X")
            XCTAssertEqual(fields.texts[place], texts[2])
            XCTAssertNotEqual(editor.draft, draft)
        }
    }
}
