import Foundation
import RimuCore

/// Development aid for photographing Settings › Rules (with
/// `RIMU_SNAPSHOT_SETTINGS=rules`); everything is in memory only, the
/// stored rules are read but never changed.
///
/// - `RIMU_SNAPSHOT_RULE_HOVER=<n>` shows row n (0 is the first) as under
///   the pointer, with its "Edit" and "Remove" links.
/// - `RIMU_SNAPSHOT_RULE_DRAG=<n>:<points>` shows row n lifted and dragged
///   that far (down is positive).
/// - `RIMU_SNAPSHOT_RULE_ROW_MENU=<n>:<x>:<y>[:up|down]` opens row n's
///   right-click menu at that point of the window, with an item highlighted.
/// - `RIMU_SNAPSHOT_RULE_EDITOR=new` opens the editor on a new rule;
///   `sample` fills it like the Figma "Rule editor" frame (367:44177),
///   `folder` like "Rule editor, folder account" (370:44963, for the second
///   account); `edit` opens the first stored rule and `edit:<n>` rule n of
///   the list.
/// - `RIMU_SNAPSHOT_RULE_COUNT=<n>` shows "<n> conversations" under "Apply
///   to mail already in the Inbox" without counting.
/// - `RIMU_SNAPSHOT_RULE_MENU=<menu>[:<row>[:<highlighted>]]` opens a menu
///   of the editor: `account`, `mode`, or `field`, `test`, `action`,
///   `mailbox` of condition or action `row` (0 by default), with a menu row
///   highlighted.
/// - `RIMU_SNAPSHOT_RULE_TOAST=removed` shows the undo toast for the first
///   rule (nothing is removed; use `RIMU_SNAPSHOT_SETTLE=1`), `failed` the
///   error toast "Couldn't save the rule".
@MainActor
enum RulesSnapshotSample {
    /// Apply what the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        await model.rules.load()
        let rows: [RuleListRow] = model.ruleRows
        if let hover = environment["RIMU_SNAPSHOT_RULE_HOVER"].flatMap({ Int($0) }), rows.indices.contains(hover) {
            model.rules.snapshotHoveredRuleID = rows[hover].id
        }
        if let drag = environment["RIMU_SNAPSHOT_RULE_DRAG"] {
            showDrag(drag, rows: rows, in: model.rules)
        }
        if let menu = environment["RIMU_SNAPSHOT_RULE_ROW_MENU"] {
            openRowMenu(menu, rows: rows, in: model.rules)
        }
        if let editor = environment["RIMU_SNAPSHOT_RULE_EDITOR"] {
            openEditor(editor, rows: rows, in: model)
        }
        if let count = environment["RIMU_SNAPSHOT_RULE_COUNT"].flatMap({ UInt32($0) }) {
            model.rules.editor?.pinMatchCount(count)
        }
        if let menu = environment["RIMU_SNAPSHOT_RULE_MENU"], let editor = model.rules.editor {
            openMenu(menu, in: editor)
        }
        switch environment["RIMU_SNAPSHOT_RULE_TOAST"] {
        case "removed":
            if let rule = rows.first?.rule {
                model.undo.present(
                    UndoOffer(
                        kind: .ruleRemoved(RemovedRule(rule: rule, order: [rule.id])), label: RuleText.removed(rule.name),
                        accountID: rule.accountId))
            }
        case "failed":
            model.showErrorToast(.mailRuleNotSaved) {}
        default:
            // Any other value, or none: no toast.
            break
        }
    }

    /// Lift a row and drag it.
    ///
    /// - Parameters:
    ///   - text: `<row>:<points>`.
    ///   - rows: The list's rows.
    ///   - rules: The rules.
    private static func showDrag(_ text: String, rows: [RuleListRow], in rules: RulesModel) {
        let parts: [Double] = text.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, let index = Int(exactly: parts[0]), rows.indices.contains(index) else {
            return
        }
        rules.dragRule(rows[index].id, by: parts[1], rowHeight: Metrics.scaled(54))
    }

    /// Open a row's right-click menu.
    ///
    /// - Parameters:
    ///   - text: `<row>:<x>:<y>[:up|down]`.
    ///   - rows: The list's rows.
    ///   - rules: The rules.
    private static func openRowMenu(_ text: String, rows: [RuleListRow], in rules: RulesModel) {
        let parts: [String] = text.split(separator: ":").map(String.init)
        guard parts.count >= 3, let index = Int(parts[0]), rows.indices.contains(index), let x = Double(parts[1]),
            let y = Double(parts[2])
        else {
            return
        }
        rules.openMenu(for: rows[index].id, at: CGPoint(x: x, y: y))
        switch parts.dropFirst(3).first {
        case "up": rules.highlightMenu(.up)
        case "down": rules.highlightMenu(.down)
        default: break  // An open-ended environment value: anything else highlights nothing.
        }
    }

    /// Open the editor in a named state.
    ///
    /// - Parameters:
    ///   - name: `new`, `sample`, `folder`, `edit` or `edit:<n>`.
    ///   - rows: The list's rows.
    ///   - model: The window model.
    private static func openEditor(_ name: String, rows: [RuleListRow], in model: AppModel) {
        let parts: [String] = name.split(separator: ":").map(String.init)
        switch parts.first {
        case "new":
            model.beginAddRule()
        case "sample":
            model.beginAddRule()
            if let editor = model.rules.editor {
                fill(
                    editor, name: "GitHub", account: 0,
                    conditions: [(.from, .contains, "github.com"), (.subject, .doesNotContain, "security alert")],
                    actions: [(.addLabel, "GitHub"), (.skipInbox, nil)])
            }
        case "folder":
            model.beginAddRule()
            if let editor = model.rules.editor {
                fill(
                    editor, name: "Newsletters", account: 1, conditions: [(.from, .contains, "substack.com")],
                    actions: [(.moveTo, "Newsletters")])
            }
        case "edit":
            let index: Int = parts.dropFirst().first.flatMap { Int($0) } ?? 0
            if rows.indices.contains(index) {
                model.beginEditRule(rows[index].id)
            }
        default:
            // Any other value: the editor stays closed.
            break
        }
    }

    /// Fill a new rule's editor.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - name: The rule's name.
    ///   - account: The position of its account.
    ///   - conditions: Field, test and text of each condition.
    ///   - actions: Each action with the name of its label or folder, if it takes one.
    private static func fill(
        _ editor: RuleEditorModel, name: String, account: Int, conditions: [(RuleField, RuleTest, String)],
        actions: [(RuleActionKind, String?)]
    ) {
        editor.name = name
        if editor.accounts.indices.contains(account) {
            editor.setAccount(editor.accounts[account].id)
        }
        for (index, condition) in conditions.enumerated() {
            if !editor.conditions.indices.contains(index) {
                editor.addCondition()
            }
            let id: UUID = editor.conditions[index].id
            editor.setField(condition.0, of: id)
            editor.setTest(condition.1, of: id)
            editor.setText(condition.2, of: id)
        }
        for (index, action) in actions.enumerated() {
            if !editor.actions.indices.contains(index) {
                editor.addAction()
            }
            let id: UUID = editor.actions[index].id
            editor.setKind(action.0, of: id)
            if let mailbox = editor.account?.mailboxes.first(where: { $0.title == action.1 }) {
                editor.setMailbox(mailbox.mailboxID, of: id)
            }
        }
    }

    /// Open one of the editor's menus.
    ///
    /// - Parameters:
    ///   - name: `<menu>[:<row>[:<highlighted>]]`.
    ///   - editor: The editor.
    private static func openMenu(_ name: String, in editor: RuleEditorModel) {
        let parts: [String] = name.split(separator: ":").map(String.init)
        let row: Int = parts.dropFirst().first.flatMap { Int($0) } ?? 0
        let condition: UUID? = editor.conditions.indices.contains(row) ? editor.conditions[row].id : nil
        let action: UUID? = editor.actions.indices.contains(row) ? editor.actions[row].id : nil
        let menu: RuleEditorMenu?
        switch parts.first {
        case "account": menu = .account
        case "mode": menu = .mode
        case "field": menu = condition.map { .field($0) }
        case "test": menu = condition.map { .test($0) }
        case "action": menu = action.map { .action($0) }
        case "mailbox": menu = action.map { .mailbox($0) }
        default: menu = nil  // An open-ended environment value: anything else opens no menu.
        }
        guard let menu else {
            return
        }
        editor.toggleMenu(menu)
        if let highlighted = parts.dropFirst(2).first.flatMap({ Int($0) }) {
            editor.highlightMenuRow(highlighted)
        }
    }
}
