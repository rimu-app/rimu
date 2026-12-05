import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Counts drafts for an editor under test: returns a scripted number and remembers what it was asked.
final class RuleCountProbe: @unchecked Sendable {
    /// Guards the state.
    private let lock: NSLock = NSLock()
    /// The drafts counted, in order.
    private var asked: [RuleDraftInfo] = []
    /// The next answer; `nil` when the count fails.
    private var answer: UInt32? = 128

    /// The drafts counted so far.
    var drafts: [RuleDraftInfo] {
        lock.withLock { asked }
    }

    /// Set the next answer.
    ///
    /// - Parameter count: The count, or `nil` for a failure.
    func setAnswer(_ count: UInt32?) {
        lock.withLock { answer = count }
    }

    /// Count a draft.
    ///
    /// - Parameter draft: The draft.
    /// - Returns: The scripted answer.
    func count(_ draft: RuleDraftInfo) -> UInt32? {
        lock.withLock {
            asked.append(draft)
            return answer
        }
    }
}

/// The rule editor's state (Figma "Settings · Rule editor"): defaults,
/// when Save is enabled, the menus per account, switching accounts, and the
/// count under "Apply to mail already in the Inbox".
@MainActor
final class RuleEditorTests: XCTestCase {
    /// A Gmail account (labels GitHub 1, Finance 2) and an IMAP account (folder Newsletters 3).
    private let accounts: [RuleEditorAccount] = [
        RuleEditorAccount(
            id: 1, name: "Work", usesLabels: true,
            mailboxes: [
                MoveDestination(mailboxID: 1, title: "GitHub", icon: .tag),
                MoveDestination(mailboxID: 2, title: "Finance", icon: .tag),
            ]),
        RuleEditorAccount(
            id: 2, name: "Personal", usesLabels: false,
            mailboxes: [MoveDestination(mailboxID: 3, title: "Newsletters", icon: .folder)]),
    ]

    /// An editor on a new rule that never counts by itself.
    ///
    /// - Parameters:
    ///   - accountID: The preselected account.
    ///   - probe: The counter.
    ///   - sleeper: The count's wait; `nil` waits for nothing.
    /// - Returns: The editor.
    private func newEditor(accountID: Int64 = 1, probe: RuleCountProbe = RuleCountProbe(), sleeper: ManualSleeper? = nil)
        -> RuleEditorModel
    {
        RuleEditorModel(
            accounts: accounts, accountID: accountID, counter: { probe.count($0) },
            sleep: { duration in try await sleeper?.sleep(duration) })
    }

    /// The stored "Receipts" rule of the Figma "Edit rule" frame.
    private var receipts: RuleInfo {
        RuleInfo(
            id: 5, accountId: 1, name: "Receipts", enabled: false, mode: .any, position: 2,
            conditions: [
                RuleConditionInfo(field: .subject, test: .contains, text: "receipt"),
                RuleConditionInfo(field: .subject, test: .contains, text: "invoice"),
                RuleConditionInfo(field: .hasAttachment, test: .yes, text: ""),
            ],
            actions: [RuleActionInfo(kind: .addLabel, mailboxId: 2), RuleActionInfo(kind: .markRead, mailboxId: nil)])
    }

    /// A new rule: no name, the given account, "All match", one condition
    /// "From contains" without text, one action "Mark as read", apply off, Save disabled.
    func testDefaultsOfANewRule() {
        let editor: RuleEditorModel = newEditor(accountID: 2)
        XCTAssertEqual(editor.title, "New rule")
        XCTAssertEqual(editor.name, "")
        XCTAssertEqual(editor.account?.name, "Personal")
        XCTAssertEqual(editor.accountIndex, 1)
        XCTAssertEqual(editor.mode, .all)
        XCTAssertEqual(editor.conditions.map(\.info), [RuleConditionInfo(field: .from, test: .contains, text: "")])
        XCTAssertEqual(editor.actions.map(\.info), [RuleActionInfo(kind: .markRead, mailboxId: nil)])
        XCTAssertFalse(editor.appliesToInbox)
        XCTAssertFalse(editor.canSave)
        XCTAssertFalse(editor.canRemoveCondition)
        XCTAssertFalse(editor.canRemoveAction)
        XCTAssertNil(editor.countCaption)
        XCTAssertTrue(editor.isEnabled)
        XCTAssertNil(editor.openMenu)
    }

    /// A stored rule opens with its content; its switch is kept and apply is off.
    func testEditingAStoredRule() {
        let editor: RuleEditorModel = RuleEditorModel(editing: receipts, accounts: accounts, counter: { _ in nil })
        XCTAssertEqual(editor.title, "Edit rule")
        XCTAssertEqual(editor.name, "Receipts")
        XCTAssertEqual(editor.mode, .any)
        XCTAssertEqual(editor.conditions.count, 3)
        XCTAssertEqual(editor.mailboxTitle(editor.actions[0].mailboxID), "Finance")
        XCTAssertEqual(editor.mailboxIcon, .tag)
        XCTAssertFalse(editor.appliesToInbox)
        XCTAssertTrue(editor.canSave)
        XCTAssertEqual(
            editor.draft,
            RuleDraftInfo(
                accountId: 1, name: "Receipts", enabled: false, mode: .any, conditions: receipts.conditions,
                actions: receipts.actions))
    }

    /// Save needs a name, a text for every text condition and a label or folder for every action that takes one.
    func testWhenSaveIsEnabled() {
        let editor: RuleEditorModel = newEditor()
        let condition: UUID = editor.conditions[0].id
        let action: UUID = editor.actions[0].id
        editor.name = "  "
        editor.setText("github.com", of: condition)
        XCTAssertFalse(editor.canSave, "a blank name")
        editor.name = " GitHub "
        XCTAssertTrue(editor.canSave)
        XCTAssertEqual(editor.draft.name, "GitHub")

        editor.setText("   ", of: condition)
        XCTAssertFalse(editor.canSave, "a text condition without text")
        editor.setField(.hasAttachment, of: condition)
        XCTAssertEqual(editor.conditions[0].test, .yes, "the field's first test")
        XCTAssertTrue(editor.canSave, "yes and no need no text")
        XCTAssertEqual(editor.draft.conditions, [RuleConditionInfo(field: .hasAttachment, test: .yes, text: "")])

        editor.setKind(.addLabel, of: action)
        XCTAssertFalse(editor.canSave, "a label action without a label")
        editor.setMailbox(1, of: action)
        XCTAssertTrue(editor.canSave)
        XCTAssertEqual(editor.draft.actions, [RuleActionInfo(kind: .addLabel, mailboxId: 1)])
        editor.setKind(.star, of: action)
        XCTAssertEqual(editor.draft.actions, [RuleActionInfo(kind: .star, mailboxId: nil)], "the label goes with its kind")

        editor.isSaving = true
        XCTAssertFalse(editor.canSave, "not twice at once")
    }

    /// Changing the field keeps a test the new field has and replaces one it has not.
    func testFieldAndTest() {
        let editor: RuleEditorModel = newEditor()
        let id: UUID = editor.conditions[0].id
        editor.setTest(.is, of: id)
        editor.setField(.toOrCc, of: id)
        XCTAssertEqual(editor.conditions[0].test, .is)
        editor.setField(.subject, of: id)
        XCTAssertEqual(editor.conditions[0].test, .contains, "Subject has no \"is\"")
        editor.setTest(.is, of: id)
        XCTAssertEqual(editor.conditions[0].test, .contains, "a test the field does not have is refused")
        editor.setTest(.doesNotContain, of: id)
        XCTAssertEqual(editor.conditions[0].test, .doesNotContain)
    }

    /// Rows are added at the end and removed by their button; the last one stays.
    func testAddingAndRemovingRows() {
        let editor: RuleEditorModel = newEditor()
        let first: UUID = editor.conditions[0].id
        editor.removeCondition(first)
        XCTAssertEqual(editor.conditions.count, 1, "the only condition cannot be removed")
        editor.addCondition()
        XCTAssertEqual(editor.conditions.map(\.field), [.from, .from])
        XCTAssertTrue(editor.canRemoveCondition)
        editor.removeCondition(first)
        XCTAssertEqual(editor.conditions.count, 1)
        XCTAssertNotEqual(editor.conditions[0].id, first)

        let action: UUID = editor.actions[0].id
        editor.removeAction(action)
        XCTAssertEqual(editor.actions.count, 1, "the only action cannot be removed")
        editor.addAction()
        editor.addAction()
        XCTAssertEqual(editor.actions.map(\.kind), [.markRead, .markRead, .markRead], "an action can be used twice")
        editor.removeAction(action)
        XCTAssertEqual(editor.actions.count, 2)
    }

    /// Each menu lists its values with the check on the current one; the
    /// action menu follows the account's kind.
    func testMenuRows() {
        let editor: RuleEditorModel = newEditor()
        let condition: UUID = editor.conditions[0].id
        let action: UUID = editor.actions[0].id
        XCTAssertEqual(
            editor.menuRows(.account),
            [
                GeneralMenuRow(title: "Work", dotIndex: 0, isCurrent: true),
                GeneralMenuRow(title: "Personal", dotIndex: 1, isCurrent: false),
            ])
        XCTAssertEqual(editor.menuRows(.mode).map(\.title), ["All match", "Any matches"])
        XCTAssertEqual(editor.menuRows(.field(condition)).filter(\.isCurrent).map(\.title), ["From"])
        XCTAssertEqual(editor.menuRows(.test(condition)).map(\.title), ["contains", "doesn't contain", "is"])
        XCTAssertEqual(editor.menuRows(.action(action)).first?.title, "Add label")
        XCTAssertEqual(editor.menuRows(.action(action)).filter(\.isCurrent).map(\.title), ["Mark as read"])
        editor.setKind(.addLabel, of: action)
        editor.setMailbox(2, of: action)
        XCTAssertEqual(
            editor.menuRows(.mailbox(action)),
            [
                GeneralMenuRow(title: "GitHub", dotIndex: nil, isCurrent: false, icon: .tag),
                GeneralMenuRow(title: "Finance", dotIndex: nil, isCurrent: true, icon: .tag),
            ])
        XCTAssertTrue(editor.menuRows(.test(UUID())).isEmpty, "a row that is gone")

        editor.setAccount(2)
        XCTAssertEqual(editor.menuRows(.action(action)).first?.title, "Move to folder")
        XCTAssertEqual(editor.menuRows(.action(action)).count, 7)
        XCTAssertEqual(editor.menuRows(.action(action)).dropFirst().first?.title, "Skip Inbox")
        XCTAssertEqual(
            editor.menuRows(.mailbox(action)),
            [GeneralMenuRow(title: "Newsletters", dotIndex: nil, isCurrent: false, icon: .folder)])
    }

    /// A menu opens on its current value, follows the arrows and the
    /// pointer, sets the chosen value and closes; its button closes it too.
    func testOpeningAndChoosing() {
        let editor: RuleEditorModel = newEditor()
        let condition: UUID = editor.conditions[0].id
        editor.toggleMenu(.mode)
        XCTAssertEqual(editor.openMenu, RuleEditorMenuState(menu: .mode, highlighted: 0))
        editor.moveMenuHighlight(by: -1)
        XCTAssertEqual(editor.openMenu?.highlighted, 0, "stops at the top")
        editor.moveMenuHighlight(by: 1)
        editor.moveMenuHighlight(by: 1)
        XCTAssertEqual(editor.openMenu?.highlighted, 1, "stops at the bottom")
        editor.chooseHighlightedMenuRow()
        XCTAssertEqual(editor.mode, .any)
        XCTAssertNil(editor.openMenu)

        editor.toggleMenu(.field(condition))
        editor.toggleMenu(.test(condition))
        XCTAssertEqual(editor.openMenu?.menu, .test(condition), "another button replaces the open menu")
        editor.highlightMenuRow(2)
        editor.chooseHighlightedMenuRow()
        XCTAssertEqual(editor.conditions[0].test, .is)

        editor.toggleMenu(.field(condition))
        editor.chooseMenuRow(5)
        XCTAssertEqual(editor.conditions[0].field, .hasAttachment)
        editor.toggleMenu(.field(condition))
        XCTAssertEqual(editor.openMenu?.highlighted, 5, "opens on the current value")
        editor.toggleMenu(.field(condition))
        XCTAssertNil(editor.openMenu, "its own button closes it")

        editor.toggleMenu(.account)
        editor.chooseMenuRow(1)
        XCTAssertEqual(editor.account?.name, "Personal")
        editor.toggleMenu(.account)
        editor.chooseMenuRow(9)
        XCTAssertEqual(editor.account?.name, "Personal", "a row that is not there changes nothing")
        XCTAssertNil(editor.openMenu)
    }

    /// Switching accounts clears labels and folders of the old account and
    /// turns "Add label" into "Move to folder" (and back) with the kind of account.
    func testSwitchingAccounts() {
        let editor: RuleEditorModel = RuleEditorModel(editing: receipts, accounts: accounts, counter: { _ in nil })
        editor.setAccount(2)
        XCTAssertEqual(
            editor.actions.map(\.info),
            [RuleActionInfo(kind: .moveTo, mailboxId: nil), RuleActionInfo(kind: .markRead, mailboxId: nil)])
        XCTAssertFalse(editor.canSave, "the folder has to be chosen again")
        XCTAssertEqual(editor.mailboxIcon, .folder)
        XCTAssertNil(editor.mailboxTitle(2), "a label of the other account")
        editor.setMailbox(3, of: editor.actions[0].id)
        XCTAssertTrue(editor.canSave)
        XCTAssertEqual(editor.draft.accountId, 2)
        editor.setAccount(1)
        XCTAssertEqual(editor.actions[0].info, RuleActionInfo(kind: .addLabel, mailboxId: nil))
        editor.setAccount(9)
        XCTAssertEqual(editor.draft.accountId, 1, "an unknown account changes nothing")
    }

    /// The count is asked once the conditions have stayed the same for 300 ms,
    /// shown as "<N> conversations", hidden while they are incomplete, and
    /// recomputed after the account, mode or conditions change.
    func testCountCaption() async throws {
        let probe: RuleCountProbe = RuleCountProbe()
        let sleeper: ManualSleeper = ManualSleeper()
        let editor: RuleEditorModel = newEditor(probe: probe, sleeper: sleeper)
        let condition: UUID = editor.conditions[0].id
        XCTAssertNil(editor.countTask, "incomplete conditions are not counted")

        editor.setText("git", of: condition)
        editor.setText("github.com", of: condition)
        try await QuickReplyFixtures.waitUntil { sleeper.pending == [RuleEditorModel.countDelay] }
        XCTAssertNil(editor.countCaption, "not known yet")
        XCTAssertTrue(probe.drafts.isEmpty, "typing restarts the wait")
        sleeper.advance()
        await editor.countTask?.value
        XCTAssertEqual(editor.countCaption, "128 conversations")
        XCTAssertEqual(probe.drafts.map(\.conditions), [[RuleConditionInfo(field: .from, test: .contains, text: "github.com")]])

        probe.setAnswer(1)
        editor.setMode(.any)
        XCTAssertEqual(editor.countCaption, "128 conversations", "the last count stays until the new one is known")
        try await QuickReplyFixtures.waitUntil { sleeper.pending.count == 1 }
        sleeper.advance()
        await editor.countTask?.value
        XCTAssertEqual(editor.countCaption, "1 conversation")
        XCTAssertEqual(probe.drafts.last?.mode, .any)

        editor.setAccount(2)
        try await QuickReplyFixtures.waitUntil { sleeper.pending.count == 1 }
        sleeper.advance()
        await editor.countTask?.value
        XCTAssertEqual(probe.drafts.last?.accountId, 2)

        editor.addCondition()
        XCTAssertNil(editor.countCaption, "hidden while a condition has no text")
        XCTAssertNil(editor.countTask)
        XCTAssertEqual(probe.drafts.count, 3)

        // The name, the actions and the apply switch do not count again.
        editor.removeCondition(editor.conditions[1].id)
        try await QuickReplyFixtures.waitUntil { sleeper.pending.count == 1 }
        sleeper.advance()
        await editor.countTask?.value
        let counted: Int = probe.drafts.count
        editor.name = "GitHub"
        editor.addAction()
        editor.appliesToInbox = true
        XCTAssertTrue(sleeper.pending.isEmpty)
        XCTAssertEqual(probe.drafts.count, counted)

        // A count that fails shows nothing.
        probe.setAnswer(nil)
        editor.setText("example.org", of: condition)
        try await QuickReplyFixtures.waitUntil { sleeper.pending.count == 1 }
        sleeper.advance()
        await editor.countTask?.value
        XCTAssertNil(editor.countCaption)
    }

    /// Where the menus hang: 4 under their button, left edges together
    /// (field 180, test 160, action 180, a label list as wide as its
    /// button); Account and the mode at the right edge; over the button
    /// when there is no room under it.
    func testMenuPlacement() {
        let id: UUID = UUID()
        let button: CGRect = CGRect(x: 211, y: 266, width: 150, height: 30)
        let field: RuleEditorMenuPlacement = RuleEditorMenuPlacement(menu: .field(id), buttonWidth: 150)
        XCTAssertEqual(field.width, 180)
        XCTAssertEqual(field.origin(button: button, rowCount: 6, containerHeight: 720), CGPoint(x: 211, y: 300))
        XCTAssertEqual(PopUpMenu.height(rowCount: 6, maxVisibleRows: nil), 178)
        XCTAssertEqual(RuleEditorMenuPlacement(menu: .test(id), buttonWidth: 140).width, 160)
        XCTAssertEqual(PopUpMenu.height(rowCount: 3, maxVisibleRows: nil), 94)
        XCTAssertEqual(RuleEditorMenuPlacement(menu: .action(id), buttonWidth: 160).width, 180)
        XCTAssertEqual(PopUpMenu.height(rowCount: 7, maxVisibleRows: nil), 206)

        let mailbox: RuleEditorMenuPlacement = RuleEditorMenuPlacement(menu: .mailbox(id), buttonWidth: 278)
        XCTAssertEqual(mailbox.width, 278)
        XCTAssertEqual(mailbox.maxVisibleRows, 12)
        XCTAssertEqual(PopUpMenu.height(rowCount: 40, maxVisibleRows: 12), 346)
        let low: CGRect = CGRect(x: 379, y: 436, width: 278, height: 30)
        XCTAssertEqual(mailbox.origin(button: low, rowCount: 40, containerHeight: 620), CGPoint(x: 379, y: 86), "over the button")
        XCTAssertEqual(mailbox.origin(button: low, rowCount: 3, containerHeight: 620), CGPoint(x: 379, y: 470))
        let middle: CGRect = CGRect(x: 379, y: 348, width: 278, height: 30)
        XCTAssertEqual(
            mailbox.origin(button: middle, rowCount: 40, containerHeight: 620), CGPoint(x: 379, y: 266),
            "no room either way: as low as it fits")

        let account: RuleEditorMenuPlacement = RuleEditorMenuPlacement(menu: .account, buttonWidth: 92)
        XCTAssertEqual(
            account.origin(button: CGRect(x: 597, y: 180, width: 92, height: 32), rowCount: 2, containerHeight: 620),
            CGPoint(x: 509, y: 216))
        XCTAssertTrue(RuleEditorMenuPlacement(menu: .mode, buttonWidth: 96).alignsTrailing)
    }
}
