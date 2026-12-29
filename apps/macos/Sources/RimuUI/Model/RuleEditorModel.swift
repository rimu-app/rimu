import Foundation
import Observation
import RimuCore

/// One condition row of the rule editor.
public struct RuleEditorCondition: Identifiable, Equatable, Sendable {
    /// Identifies the row while the editor is open.
    public let id: UUID
    /// The part of the message looked at.
    public var field: RuleField
    /// What is asked of it.
    public var test: RuleTest
    /// The typed text (kept, but not used, while the test is yes or no).
    public var text: String

    /// Create a row.
    ///
    /// - Parameters:
    ///   - id: Its identity (a new one by default).
    ///   - field: The field.
    ///   - test: The test.
    ///   - text: The text.
    public init(id: UUID = UUID(), field: RuleField, test: RuleTest, text: String) {
        self.id = id
        self.field = field
        self.test = test
        self.text = text
    }

    /// Whether the row has all it needs: a text for the tests that take one.
    public var isComplete: Bool {
        !RuleText.takesText(test) || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The row as the core stores it (no text for yes and no).
    public var info: RuleConditionInfo {
        RuleConditionInfo(field: field, test: test, text: RuleText.takesText(test) ? text : "")
    }
}

/// One action row of the rule editor.
public struct RuleEditorAction: Identifiable, Equatable, Sendable {
    /// Identifies the row while the editor is open.
    public let id: UUID
    /// What it does.
    public var kind: RuleActionKind
    /// The chosen label or folder, for the kinds that take one.
    public var mailboxID: Int64?

    /// Create a row.
    ///
    /// - Parameters:
    ///   - id: Its identity (a new one by default).
    ///   - kind: The action.
    ///   - mailboxID: Its label or folder, if chosen.
    public init(id: UUID = UUID(), kind: RuleActionKind, mailboxID: Int64? = nil) {
        self.id = id
        self.kind = kind
        self.mailboxID = mailboxID
    }

    /// Whether the row has all it needs: a label or folder for the kinds that take one.
    public var isComplete: Bool {
        !RuleText.takesMailbox(kind) || mailboxID != nil
    }

    /// The row as the core stores it (no mailbox for the kinds that take none).
    public var info: RuleActionInfo {
        RuleActionInfo(kind: kind, mailboxId: RuleText.takesMailbox(kind) ? mailboxID : nil)
    }
}

/// An account as the rule editor needs it.
public struct RuleEditorAccount: Identifiable, Equatable, Sendable {
    /// The account id.
    public let id: Int64
    /// Its name in the Account pop-up.
    public let name: String
    /// Whether it has labels (Gmail): decides the action menu and the value's icon.
    public let usesLabels: Bool
    /// Its labels or folders in tree order, with decoded "Parent / Child" names.
    public let mailboxes: [MoveDestination]

    /// Create an account.
    ///
    /// - Parameters:
    ///   - id: The account id.
    ///   - name: Its name.
    ///   - usesLabels: Whether it has labels.
    ///   - mailboxes: Its labels or folders.
    public init(id: Int64, name: String, usesLabels: Bool, mailboxes: [MoveDestination]) {
        self.id = id
        self.name = name
        self.usesLabels = usesLabels
        self.mailboxes = mailboxes
    }
}

/// A pop-up menu of the rule editor.
public enum RuleEditorMenu: Hashable, Sendable {
    /// "Account": the accounts.
    case account
    /// "All match" / "Any matches".
    case mode
    /// A condition's field.
    case field(UUID)
    /// A condition's test.
    case test(UUID)
    /// An action's kind.
    case action(UUID)
    /// An action's label or folder.
    case mailbox(UUID)
}

/// The open menu of the rule editor.
public struct RuleEditorMenuState: Equatable, Sendable {
    /// Which menu.
    public let menu: RuleEditorMenu
    /// The highlighted row (arrows, pointer).
    public var highlighted: Int
}

/// The rule editor dialog's state (Figma "Settings · Rule editor"): the
/// fields of a new or stored rule, its pop-up menus, whether it can be
/// saved, and the count of Inbox conversations it would match. While it is
/// saved it is locked: no control changes it or opens a menu.
@MainActor
@Observable
public final class RuleEditorModel {
    /// How long the conditions must stay unchanged before they are counted.
    public static let countDelay: Duration = .milliseconds(300)

    /// Identifies this opening of the editor.
    let id: UUID = UUID()
    /// The stored rule being edited; `nil` for a new rule.
    public let ruleID: Int64?
    /// The account the stored rule belongs to; `nil` for a new rule.
    public let originalAccountID: Int64?
    /// Whether the saved rule runs on new mail (a new rule does; an edited one keeps its switch).
    public let isEnabled: Bool
    /// The accounts, in sidebar order.
    public private(set) var accounts: [RuleEditorAccount]

    /// The name.
    public var name: String {
        get { typedName }
        set {
            if !isSaving {
                typedName = newValue
            }
        }
    }
    /// `name` as stored.
    private var typedName: String
    /// The account whose Inbox the rule works on.
    public private(set) var accountID: Int64
    /// Whether all conditions must match or any one.
    public private(set) var mode: RuleMatchMode
    /// The condition rows, at least one.
    public private(set) var conditions: [RuleEditorCondition]
    /// The action rows, at least one.
    public private(set) var actions: [RuleEditorAction]
    /// "Apply to mail already in the Inbox": off whenever the editor opens.
    public var appliesToInbox: Bool {
        get { isApplyChecked }
        set {
            if !isSaving {
                isApplyChecked = newValue
            }
        }
    }
    /// `appliesToInbox` as stored.
    private var isApplyChecked: Bool = false
    /// The Inbox conversations the conditions match, once counted; `nil`
    /// while they are incomplete or not counted yet.
    public private(set) var matchCount: UInt32?
    /// The open pop-up menu, if any.
    public private(set) var openMenu: RuleEditorMenuState?
    /// Whether a save is under way: Save waits, and the editor is locked.
    public private(set) var isSaving: Bool = false

    /// Counts the Inbox conversations a draft matches, off the main thread; `nil` when it cannot.
    @ObservationIgnored private let counter: @Sendable (RuleDraftInfo) async -> UInt32?
    /// How to wait before counting (tests drive it by hand).
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// The waiting or running count; exposed so tests can await it.
    @ObservationIgnored public private(set) var countTask: Task<Void, Never>?

    /// Open the editor on a new rule: no name, mode "All match", one
    /// condition "From contains" without text and one action "Mark as read".
    ///
    /// - Parameters:
    ///   - accounts: The accounts, in sidebar order (at least one).
    ///   - accountID: The account preselected (the one new mail is written from).
    ///   - counter: Counts the Inbox conversations a draft matches; `nil` when it cannot.
    ///   - sleep: How to wait before counting; defaults to `Task.sleep(for:)` (see ``RealSleep``).
    public init(
        accounts: [RuleEditorAccount], accountID: Int64,
        counter: @escaping @Sendable (RuleDraftInfo) async -> UInt32?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = RealSleep.wait
    ) {
        self.ruleID = nil
        self.originalAccountID = nil
        self.isEnabled = true
        self.accounts = accounts
        self.typedName = ""
        self.accountID = accountID
        self.mode = .all
        self.conditions = [Self.newCondition()]
        self.actions = [Self.newAction()]
        self.counter = counter
        self.sleep = sleep
        scheduleCount()
    }

    /// Open the editor on a stored rule.
    ///
    /// - Parameters:
    ///   - rule: The rule.
    ///   - accounts: The accounts, in sidebar order.
    ///   - counter: Counts the Inbox conversations a draft matches; `nil` when it cannot.
    ///   - sleep: How to wait before counting; defaults to `Task.sleep(for:)` (see ``RealSleep``).
    public init(
        editing rule: RuleInfo, accounts: [RuleEditorAccount],
        counter: @escaping @Sendable (RuleDraftInfo) async -> UInt32?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = RealSleep.wait
    ) {
        self.ruleID = rule.id
        self.originalAccountID = rule.accountId
        self.isEnabled = rule.enabled
        self.accounts = accounts
        self.typedName = rule.name
        self.accountID = rule.accountId
        self.mode = rule.mode
        self.conditions = rule.conditions.map { RuleEditorCondition(field: $0.field, test: $0.test, text: $0.text) }
        self.actions = rule.actions.map { RuleEditorAction(kind: $0.kind, mailboxID: $0.mailboxId) }
        self.counter = counter
        self.sleep = sleep
        scheduleCount()
    }

    /// The condition a new rule starts with and "Add condition" adds.
    ///
    /// - Returns: "From contains", without text.
    static func newCondition() -> RuleEditorCondition {
        RuleEditorCondition(field: .from, test: .contains, text: "")
    }

    /// The action a new rule starts with and "Add action" adds.
    ///
    /// - Returns: "Mark as read".
    static func newAction() -> RuleEditorAction {
        RuleEditorAction(kind: .markRead)
    }

    // MARK: What the dialog shows

    /// The dialog's title: "New rule" or "Edit rule".
    public var title: String {
        ruleID == nil ? "New rule" : "Edit rule"
    }

    /// The selected account.
    public var account: RuleEditorAccount? {
        accounts.first { $0.id == accountID }
    }

    /// The selected account's position among the accounts (picks its icon).
    public var accountIndex: Int? {
        accounts.firstIndex { $0.id == accountID }
    }

    /// Whether every condition has what it needs.
    public var conditionsComplete: Bool {
        !conditions.isEmpty && conditions.allSatisfy(\.isComplete)
    }

    /// Whether Save is enabled: a name, complete conditions, and a label or
    /// folder for every action that takes one.
    public var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && conditionsComplete && !actions.isEmpty
            && actions.allSatisfy(\.isComplete) && !isSaving
    }

    /// Whether a condition row shows its remove button (the last one cannot be removed).
    public var canRemoveCondition: Bool {
        conditions.count > 1
    }

    /// Whether an action row shows its remove button (the last one cannot be removed).
    public var canRemoveAction: Bool {
        actions.count > 1
    }

    /// The caption under "Apply to mail already in the Inbox": "128
    /// conversations"; `nil` while the conditions are incomplete or the
    /// count is not known.
    public var countCaption: String? {
        guard conditionsComplete, let matchCount else {
            return nil
        }
        return RuleText.conversations(matchCount)
    }

    /// The rule as the core saves it.
    public var draft: RuleDraftInfo {
        RuleDraftInfo(
            accountId: accountID, name: name.trimmingCharacters(in: .whitespacesAndNewlines), enabled: isEnabled, mode: mode,
            conditions: conditions.map(\.info), actions: actions.map(\.info))
    }

    /// The name of a label or folder of the selected account.
    ///
    /// - Parameter mailboxID: The mailbox.
    /// - Returns: Its "Parent / Child" name, or `nil` when the account has no such mailbox.
    public func mailboxTitle(_ mailboxID: Int64?) -> String? {
        guard let mailboxID else {
            return nil
        }
        return account?.mailboxes.first { $0.mailboxID == mailboxID }?.title
    }

    /// The icon of an action's value pop-up and of its menu rows.
    public var mailboxIcon: Icon {
        account?.usesLabels == true ? .tag : .folder
    }

    // MARK: Editing

    /// Lock the editor for its save; an open menu closes.
    func beginSaving() {
        isSaving = true
        closeMenu()
    }

    /// Take changes again: the save ended.
    func endSaving() {
        isSaving = false
    }

    /// Choose the account. Labels and folders chosen in the old account are
    /// cleared; when the kind of account changes, "Add label" becomes "Move
    /// to folder" and the other way round, so every action is one the new
    /// account's menu offers.
    ///
    /// - Parameter id: The account.
    public func setAccount(_ id: Int64) {
        guard !isSaving, id != accountID, let chosen = accounts.first(where: { $0.id == id }) else {
            return
        }
        accountID = id
        actions = actions.map { action in
            var changed: RuleEditorAction = action
            switch action.kind {
            case .addLabel, .moveTo:
                changed.kind = chosen.usesLabels ? .addLabel : .moveTo
                changed.mailboxID = nil
            case .skipInbox, .markRead, .star, .moveToTrash, .markSpam, .dontNotify:
                changed.mailboxID = nil
            }
            return changed
        }
        scheduleCount()
    }

    /// Choose the match mode.
    ///
    /// - Parameter mode: All or any.
    public func setMode(_ mode: RuleMatchMode) {
        guard !isSaving, mode != self.mode else {
            return
        }
        self.mode = mode
        scheduleCount()
    }

    /// Choose a condition's field; a test the new field does not have
    /// becomes the field's first test.
    ///
    /// - Parameters:
    ///   - field: The field.
    ///   - id: The condition row.
    public func setField(_ field: RuleField, of id: UUID) {
        guard !isSaving, let index = conditions.firstIndex(where: { $0.id == id }), conditions[index].field != field else {
            return
        }
        conditions[index].field = field
        let tests: [RuleTest] = RuleText.tests(for: field)
        if !tests.contains(conditions[index].test), let first = tests.first {
            conditions[index].test = first
        }
        scheduleCount()
    }

    /// Choose a condition's test.
    ///
    /// - Parameters:
    ///   - test: The test; one the row's field has.
    ///   - id: The condition row.
    public func setTest(_ test: RuleTest, of id: UUID) {
        guard !isSaving, let index = conditions.firstIndex(where: { $0.id == id }), conditions[index].test != test,
            RuleText.tests(for: conditions[index].field).contains(test)
        else {
            return
        }
        conditions[index].test = test
        scheduleCount()
    }

    /// Type a condition's text.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - id: The condition row.
    public func setText(_ text: String, of id: UUID) {
        guard !isSaving, let index = conditions.firstIndex(where: { $0.id == id }), conditions[index].text != text else {
            return
        }
        conditions[index].text = text
        scheduleCount()
    }

    /// Add a condition row at the end ("Add condition").
    public func addCondition() {
        guard !isSaving else {
            return
        }
        conditions.append(Self.newCondition())
        scheduleCount()
    }

    /// Remove a condition row; the last one stays.
    ///
    /// - Parameter id: The row.
    public func removeCondition(_ id: UUID) {
        guard !isSaving, canRemoveCondition else {
            return
        }
        conditions.removeAll { $0.id == id }
        closeMenu()
        scheduleCount()
    }

    /// Choose an action's kind; a label or folder is kept only between the two kinds that take one.
    ///
    /// - Parameters:
    ///   - kind: The action.
    ///   - id: The action row.
    public func setKind(_ kind: RuleActionKind, of id: UUID) {
        guard !isSaving, let index = actions.firstIndex(where: { $0.id == id }), actions[index].kind != kind else {
            return
        }
        actions[index].kind = kind
        if !RuleText.takesMailbox(kind) {
            actions[index].mailboxID = nil
        }
    }

    /// Choose an action's label or folder.
    ///
    /// - Parameters:
    ///   - mailboxID: The mailbox, one of the selected account's.
    ///   - id: The action row.
    public func setMailbox(_ mailboxID: Int64, of id: UUID) {
        guard !isSaving, let index = actions.firstIndex(where: { $0.id == id }) else {
            return
        }
        actions[index].mailboxID = mailboxID
    }

    /// Forget labels or folders that went away while the editor was open,
    /// also during its save: they leave the accounts' menus, an action that
    /// named one has none again (so the rule cannot be saved until another is
    /// chosen), and an open label or folder menu closes.
    ///
    /// - Parameter ids: The mailboxes that went.
    public func dropMailboxes(_ ids: Set<Int64>) {
        let listed: Bool = accounts.contains { account in account.mailboxes.contains { $0.mailboxID.map(ids.contains) == true } }
        let chosen: Bool = actions.contains { $0.mailboxID.map(ids.contains) == true }
        guard listed || chosen else {
            return
        }
        accounts = accounts.map { account in
            RuleEditorAccount(
                id: account.id, name: account.name, usesLabels: account.usesLabels,
                mailboxes: account.mailboxes.filter { $0.mailboxID.map(ids.contains) != true })
        }
        for index in actions.indices where actions[index].mailboxID.map(ids.contains) == true {
            actions[index].mailboxID = nil
        }
        switch openMenu?.menu {
        case .mailbox:
            openMenu = nil
        case .account, .mode, .field, .test, .action, nil:
            break
        }
    }

    /// Add an action row at the end ("Add action").
    public func addAction() {
        guard !isSaving else {
            return
        }
        actions.append(Self.newAction())
    }

    /// Remove an action row; the last one stays.
    ///
    /// - Parameter id: The row.
    public func removeAction(_ id: UUID) {
        guard !isSaving, canRemoveAction else {
            return
        }
        actions.removeAll { $0.id == id }
        closeMenu()
    }

    // MARK: Menus

    /// The rows of a menu, in order, with the check on the current value.
    ///
    /// - Parameter menu: Which menu.
    /// - Returns: The rows; empty for a row that is gone.
    public func menuRows(_ menu: RuleEditorMenu) -> [GeneralMenuRow] {
        switch menu {
        case .account:
            return accounts.enumerated().map { index, account in
                GeneralMenuRow(title: account.name, dotIndex: index, isCurrent: account.id == accountID)
            }
        case .mode:
            return RuleText.modes.map { GeneralMenuRow(title: RuleText.title(of: $0), dotIndex: nil, isCurrent: $0 == mode) }
        case .field(let id):
            let current: RuleField? = conditions.first { $0.id == id }?.field
            return RuleText.fields.map {
                GeneralMenuRow(title: RuleText.title(of: $0), dotIndex: nil, isCurrent: $0 == current)
            }
        case .test(let id):
            guard let condition = conditions.first(where: { $0.id == id }) else {
                return []
            }
            return RuleText.tests(for: condition.field).map {
                GeneralMenuRow(title: RuleText.title(of: $0), dotIndex: nil, isCurrent: $0 == condition.test)
            }
        case .action(let id):
            let current: RuleActionKind? = actions.first { $0.id == id }?.kind
            return actionKinds.map { GeneralMenuRow(title: RuleText.title(of: $0), dotIndex: nil, isCurrent: $0 == current) }
        case .mailbox(let id):
            let current: Int64? = actions.first { $0.id == id }?.mailboxID
            let icon: Icon = mailboxIcon
            return (account?.mailboxes ?? []).map {
                GeneralMenuRow(title: $0.title, dotIndex: nil, isCurrent: $0.mailboxID == current, icon: icon)
            }
        }
    }

    /// The action menu of the selected account.
    public var actionKinds: [RuleActionKind] {
        RuleText.actionKinds(usesLabels: account?.usesLabels ?? false)
    }

    /// Open a menu with its current value highlighted, or close it when it
    /// is the open one (a click on its button).
    ///
    /// - Parameter menu: Which menu.
    public func toggleMenu(_ menu: RuleEditorMenu) {
        guard !isSaving else {
            return
        }
        if openMenu?.menu == menu {
            openMenu = nil
            return
        }
        openMenu = RuleEditorMenuState(menu: menu, highlighted: menuRows(menu).firstIndex(where: \.isCurrent) ?? 0)
    }

    /// Close the open menu (Esc, a click outside, a choice).
    public func closeMenu() {
        openMenu = nil
    }

    /// Highlight a row of the open menu (the pointer is over it).
    ///
    /// - Parameter index: The row.
    public func highlightMenuRow(_ index: Int) {
        openMenu?.highlighted = index
    }

    /// Move the open menu's highlight with the arrow keys, stopping at the ends.
    ///
    /// - Parameter delta: +1 for down, -1 for up.
    public func moveMenuHighlight(by delta: Int) {
        guard let state = openMenu else {
            return
        }
        let count: Int = menuRows(state.menu).count
        guard count > 0 else {
            return
        }
        openMenu?.highlighted = min(max(state.highlighted + delta, 0), count - 1)
    }

    /// Choose the highlighted row of the open menu (Return).
    public func chooseHighlightedMenuRow() {
        guard let state = openMenu else {
            return
        }
        chooseMenuRow(state.highlighted)
    }

    /// Choose a row of the open menu (a click, Return): set the value and close the menu.
    ///
    /// - Parameter index: The row.
    public func chooseMenuRow(_ index: Int) {
        guard let menu = openMenu?.menu else {
            return
        }
        switch menu {
        case .account:
            if accounts.indices.contains(index) {
                setAccount(accounts[index].id)
            }
        case .mode:
            if RuleText.modes.indices.contains(index) {
                setMode(RuleText.modes[index])
            }
        case .field(let id):
            if RuleText.fields.indices.contains(index) {
                setField(RuleText.fields[index], of: id)
            }
        case .test(let id):
            let tests: [RuleTest] = conditions.first { $0.id == id }.map { RuleText.tests(for: $0.field) } ?? []
            if tests.indices.contains(index) {
                setTest(tests[index], of: id)
            }
        case .action(let id):
            let kinds: [RuleActionKind] = actionKinds
            if kinds.indices.contains(index) {
                setKind(kinds[index], of: id)
            }
        case .mailbox(let id):
            let mailboxes: [MoveDestination] = account?.mailboxes ?? []
            if mailboxes.indices.contains(index), let mailboxID = mailboxes[index].mailboxID {
                setMailbox(mailboxID, of: id)
            }
        }
        openMenu = nil
    }

    // MARK: The count

    /// Count again once the account, mode and conditions have stayed the
    /// same for `countDelay`. Incomplete conditions are not counted and the
    /// caption goes; otherwise the last count stays until the new one is known.
    private func scheduleCount() {
        countTask?.cancel()
        countTask = nil
        guard conditionsComplete else {
            matchCount = nil
            return
        }
        let draft: RuleDraftInfo = self.draft
        let counter: @Sendable (RuleDraftInfo) async -> UInt32? = self.counter
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        countTask = Task { @MainActor [weak self] in
            do {
                try await sleep(Self.countDelay)
            } catch {
                return
            }
            let count: UInt32? = await counter(draft)
            guard let self, !Task.isCancelled else {
                return
            }
            self.matchCount = count
        }
    }

    /// Stop counting (the editor closed).
    public func stopCounting() {
        countTask?.cancel()
        countTask = nil
    }

    /// Show a count without asking the core (development snapshots).
    ///
    /// - Parameter count: The count to show.
    func pinMatchCount(_ count: UInt32) {
        stopCounting()
        matchCount = count
    }
}
