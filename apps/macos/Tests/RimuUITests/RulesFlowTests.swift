import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Settings › Rules end to end over the fake core: the list, the toggle,
/// Remove with undo, the editor's save (and its failure), "apply to mail
/// already in the Inbox", and what the rules did in Activity.
@MainActor
final class RulesFlowTests: XCTestCase {
    /// A model with a Gmail account "Work" (1; labels GitHub 11 and Finance
    /// 12) and an IMAP account "Personal" (2; folder Newsletters 21), secrets for both.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "home@example.com", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "GitHub", kind: .folder)
        service.addMailbox(id: 12, accountID: 1, name: "Finance", kind: .folder)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Newsletters", kind: .folder)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// A draft with one "From contains" condition.
    private func draft(_ name: String, account: Int64, from: String, actions: [RuleActionInfo], enabled: Bool = true)
        -> RuleDraftInfo
    {
        RuleDraftInfo(
            accountId: account, name: name, enabled: enabled, mode: .all,
            conditions: [RuleConditionInfo(field: .from, test: .contains, text: from)], actions: actions)
    }

    /// Store the sample rules: Newsletters (Personal), then GitHub and Receipts (Work).
    ///
    /// - Parameter service: The fake.
    /// - Returns: The ids of Newsletters, GitHub and Receipts.
    private func seed(_ service: FakeMailService) throws -> (news: Int64, github: Int64, receipts: Int64) {
        let news: Int64 = try service.createRule(
            draft: draft("Newsletters", account: 2, from: "substack.com", actions: [RuleActionInfo(kind: .moveTo, mailboxId: 21)]))
        let github: Int64 = try service.createRule(
            draft: draft(
                "GitHub", account: 1, from: "github.com",
                actions: [RuleActionInfo(kind: .addLabel, mailboxId: 11), RuleActionInfo(kind: .skipInbox, mailboxId: nil)]))
        let receipts: Int64 = try service.createRule(
            draft: draft(
                "Receipts", account: 1, from: "billing", actions: [RuleActionInfo(kind: .addLabel, mailboxId: 12)],
                enabled: false))
        return (news, github, receipts)
    }

    /// Wait until a condition holds (background work runs on other threads).
    ///
    /// - Parameter condition: The condition.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// One list of every account's rules: by account in sidebar order, then
    /// by position, with the account's icon position and the summary.
    func testListOrderAndSummaries() async throws {
        let (service, model) = await makeApp()
        _ = try seed(service)
        let before: Int = service.ruleStore.mainThreadCalls
        await model.rules.load()
        XCTAssertEqual(service.ruleStore.mainThreadCalls, before, "read off the main thread")
        XCTAssertEqual(model.ruleRows.map(\.rule.name), ["GitHub", "Receipts", "Newsletters"])
        XCTAssertEqual(model.ruleRows.map(\.accountIndex), [0, 0, 1])
        XCTAssertEqual(
            model.ruleRows.map(\.summary),
            ["From github.com · Label GitHub, skip Inbox", "From billing · Label Finance", "From substack.com · Move to Newsletters"])
        XCTAssertEqual(model.ruleRows.map(\.rule.enabled), [true, false, true])
    }

    /// A row's toggle switches the rule at once.
    func testToggle() async throws {
        let (service, model) = await makeApp()
        let ids = try seed(service)
        await model.rules.load()
        await model.setRuleEnabled(ids.receipts, enabled: true)
        XCTAssertEqual(service.ruleStore.all.first { $0.id == ids.receipts }?.enabled, true)
        XCTAssertEqual(model.ruleRows.map(\.rule.enabled), [true, true, true])
        await model.setRuleEnabled(ids.github, enabled: false)
        XCTAssertEqual(model.ruleRows.map(\.rule.enabled), [false, true, true])
        XCTAssertNil(model.notice)
    }

    /// Remove deletes at once and offers undo in the Settings window; Undo
    /// brings the rule back with the same content at the same place.
    func testRemoveAndUndo() async throws {
        let (service, model) = await makeApp()
        let ids = try seed(service)
        await model.rules.load()
        let original: RuleInfo = try XCTUnwrap(model.rules.rules.first { $0.id == ids.github })
        await model.removeRule(ids.github)
        XCTAssertEqual(model.ruleRows.map(\.rule.name), ["Receipts", "Newsletters"])
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        XCTAssertEqual(offer.label, "Removed GitHub")
        XCTAssertTrue(UndoToastStyle.showsInSettings(offer))
        XCTAssertEqual(UndoToastStyle(offer: offer).icon, .check)
        XCTAssertEqual(offer.accountID, 1)

        await model.undoFromBar()
        XCTAssertEqual(model.ruleRows.map(\.rule.name), ["GitHub", "Receipts", "Newsletters"], "back at its place")
        let restored: RuleInfo = try XCTUnwrap(model.ruleRows.first?.rule)
        XCTAssertEqual(restored.conditions, original.conditions)
        XCTAssertEqual(restored.actions, original.actions)
        XCTAssertEqual(restored.enabled, original.enabled)
        XCTAssertEqual(restored.mode, original.mode)
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.notice)
    }

    /// "Add rule" opens the editor for the "New mail from" account; Save
    /// stores the rule and closes the editor; Cancel closes without saving.
    func testAddingARule() async throws {
        let (service, model) = await makeApp()
        model.general.newMailAccountID = 2
        model.beginAddRule()
        var editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        XCTAssertEqual(editor.account?.name, "Personal")
        XCTAssertEqual(editor.accounts.map(\.name), ["Work", "Personal"])
        XCTAssertEqual(editor.accounts.map { $0.mailboxes.map(\.title) }, [["Finance", "GitHub"], ["Newsletters"]])
        model.cancelRuleEditor()
        XCTAssertNil(model.rules.editor)
        XCTAssertTrue(service.ruleStore.all.isEmpty)

        model.general.newMailAccountID = nil
        model.beginAddRule()
        editor = try XCTUnwrap(model.rules.editor)
        XCTAssertEqual(editor.account?.name, "Work", "else the first account")
        await model.saveRuleEditor()
        XCTAssertNotNil(model.rules.editor, "an incomplete rule is not saved")
        editor.name = "GitHub"
        editor.setText("github.com", of: editor.conditions[0].id)
        editor.setKind(.addLabel, of: editor.actions[0].id)
        editor.setMailbox(11, of: editor.actions[0].id)
        await model.saveRuleEditor()
        XCTAssertNil(model.rules.editor)
        XCTAssertNil(model.errorToast)
        XCTAssertEqual(model.ruleRows.map(\.summary), ["From github.com · Label GitHub"])
        XCTAssertEqual(service.ruleStore.all.map(\.enabled), [true])
        XCTAssertTrue(service.ruleStore.appliedRules.isEmpty, "apply is off unless switched on")
    }

    /// "Edit" opens the stored rule; saving replaces its content in place.
    /// Moved to another account, it becomes a rule of that account.
    func testEditingARule() async throws {
        let (service, model) = await makeApp()
        let ids = try seed(service)
        await model.rules.load()
        model.beginEditRule(ids.receipts)
        var editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        XCTAssertEqual(editor.title, "Edit rule")
        editor.name = "Bills"
        editor.setMode(.any)
        await model.saveRuleEditor()
        XCTAssertEqual(model.ruleRows.map(\.rule.name), ["GitHub", "Bills", "Newsletters"])
        let saved: RuleInfo = try XCTUnwrap(model.ruleRows.first { $0.id == ids.receipts }?.rule)
        XCTAssertEqual(saved.mode, .any)
        XCTAssertFalse(saved.enabled, "its switch is kept")

        model.beginEditRule(ids.github)
        editor = try XCTUnwrap(model.rules.editor)
        editor.setAccount(2)
        XCTAssertFalse(editor.canSave)
        editor.setMailbox(21, of: editor.actions[0].id)
        await model.saveRuleEditor()
        XCTAssertNil(model.rules.editor)
        XCTAssertEqual(model.ruleRows.map(\.rule.name), ["Bills", "Newsletters", "GitHub"])
        XCTAssertEqual(model.ruleRows.last?.summary, "From github.com · Move to Newsletters, skip Inbox")
        XCTAssertEqual(model.ruleRows.last?.rule.id, ids.github, "the same rule")
    }

    /// A save that fails keeps the editor open and shows the error toast in
    /// the Settings window; Retry saves again.
    func testSaveFailure() async throws {
        let (service, model) = await makeApp()
        model.beginAddRule()
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.name = "GitHub"
        editor.setText("github.com", of: editor.conditions[0].id)
        service.ruleStore.failSave(with: RuleError.Storage(message: "disk full"))
        await model.saveRuleEditor()
        XCTAssertTrue(model.rules.editor === editor, "the editor stays open")
        XCTAssertFalse(editor.isSaving)
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        XCTAssertEqual(model.errorToast?.message, "Couldn't save the rule")
        XCTAssertEqual(model.errorToast?.action, "Retry")
        XCTAssertEqual(model.errorToast?.showsInSettings, true)
        XCTAssertEqual(ErrorToast.ruleNotSaved.showsInSettings, false)

        await model.retryErrorToast()
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved, "still failing")
        service.ruleStore.failSave(with: nil)
        await model.retryErrorToast()
        XCTAssertNil(model.errorToast)
        XCTAssertNil(model.rules.editor)
        XCTAssertEqual(model.ruleRows.map(\.rule.name), ["GitHub"])
    }

    /// With "Apply to mail already in the Inbox" on, the saved rule runs on
    /// the Inbox in the background: its result is logged and what it queued
    /// is delivered. The caption comes from the core's count.
    func testApplyToInbox() async throws {
        let (service, model) = await makeApp()
        service.ruleStore.setCount(41)
        model.beginAddRule()
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.name = "GitHub"
        editor.setText("github.com", of: editor.conditions[0].id)
        await waitUntil { editor.countCaption != nil }
        XCTAssertEqual(editor.countCaption, "41 conversations")
        XCTAssertEqual(service.ruleStore.countedDrafts.last?.conditions.first?.text, "github.com")
        XCTAssertEqual(service.ruleStore.mainThreadCalls, 0, "counted off the main thread")

        editor.appliesToInbox = true
        service.ruleStore.setRuns([RuleRun(ruleId: 1, name: "GitHub", matched: 41, acted: 40, skipped: nil)], for: 1)
        await model.saveRuleEditor()
        XCTAssertNil(model.rules.editor)
        await waitUntil { !model.activity.entries.isEmpty && service.deliverCalls == [1] }
        XCTAssertEqual(service.ruleStore.appliedRules, [1])
        XCTAssertEqual(model.activity.entries.map(\.text), ["Ran rule GitHub"])
        XCTAssertEqual(model.activity.entries.first?.result, "40 messages")
        XCTAssertEqual(model.activity.entries.first?.accountName, "Work")
        XCTAssertEqual(service.deliverCalls, [1], "what the rule queued goes to the server")
        XCTAssertEqual(service.ruleStore.mainThreadCalls, 0)
    }

    /// A run that fails as a whole is an error line with the core's message as its details.
    func testApplyFailureIsLogged() async throws {
        let (service, model) = await makeApp()
        service.ruleStore.failApply(with: RimuError.Storage(message: "disk full"))
        model.beginAddRule()
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.name = "GitHub"
        editor.setText("github.com", of: editor.conditions[0].id)
        editor.appliesToInbox = true
        await model.saveRuleEditor()
        XCTAssertEqual(model.activity.entries.map(\.text), ["Couldn't run rule GitHub"])
        XCTAssertEqual(model.activity.entries.first?.status, .error)
        XCTAssertNotNil(model.activity.entries.first?.detail)
        XCTAssertTrue(service.deliverCalls.isEmpty)
    }

    /// Rules that ran on live mail are logged and their queued actions
    /// delivered at once; a run that changed nothing delivers nothing.
    func testLiveRulesAreLoggedAndDelivered() async {
        let (service, model) = await makeApp()
        await model.handle(
            .rulesRan(
                accountId: 2,
                rules: [
                    RuleRun(ruleId: 1, name: "Newsletters", matched: 3, acted: 3, skipped: nil),
                    RuleRun(ruleId: 2, name: "Receipts", matched: 1, acted: 0, skipped: .folderMissing(name: nil)),
                ]))
        XCTAssertEqual(model.activity.entries.map(\.text), ["Couldn't run rule Receipts", "Ran rule Newsletters"])
        XCTAssertEqual(model.activity.entries.map(\.result), ["Folder not found", "3 messages"])
        XCTAssertEqual(model.activity.entries.map(\.accountName), ["Personal", "Personal"])
        await waitUntil { service.deliverCalls == [2] }
        XCTAssertEqual(service.deliverCalls, [2])

        await model.handle(
            .rulesRan(accountId: 1, rules: [RuleRun(ruleId: 3, name: "Quiet", matched: 2, acted: 0, skipped: nil)]))
        await model.delivery.waitUntilIdle()
        XCTAssertEqual(service.deliverCalls, [2], "nothing was queued")
        XCTAssertEqual(model.activity.entries.count, 2)
        XCTAssertNil(model.push.states[1], "a rules event says nothing about the connection")
    }

    /// What the rules did during a sync round is logged after the round's own lines.
    func testRulesOfASyncRoundAreLogged() async {
        let (service, model) = await makeApp()
        service.setSyncSummary(
            SyncSummary(
                sent: 0, sendFailures: 0, newMessages: 2, actionsApplied: 2, actionsRejected: 0, indexed: 0,
                rules: [RuleRun(ruleId: 1, name: "GitHub", matched: 2, acted: 2, skipped: nil)]),
            for: 1)
        await model.syncNow()
        let work: [ActivityEntry] = model.activity.entries.filter { $0.accountID == 1 }
        XCTAssertEqual(work.map(\.text), ["Ran rule GitHub", "Synced"])
        XCTAssertEqual(work.first?.result, "2 messages")
    }

    /// Removing an account closes an open editor (the list is read again; the core drops the account's rules).
    func testRemovingAnAccount() async throws {
        let (service, model) = await makeApp()
        _ = try seed(service)
        await model.rules.load()
        model.beginAddRule()
        try await model.removeAccount(2)
        XCTAssertNil(model.rules.editor)
        XCTAssertEqual(service.calls.filter { $0 == "removeAccount" }.count, 1)
    }
}
