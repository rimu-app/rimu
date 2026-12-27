import Foundation
import RimuCore

/// Settings › Rules: the list, the rule editor, and what the rules did
/// (Activity lines, delivering what they queued).
extension AppModel {
    // MARK: The list

    /// The accounts as the rule editor needs them, in sidebar order: name,
    /// kind, and labels or folders with their "Parent / Child" names.
    var ruleEditorAccounts: [RuleEditorAccount] {
        sidebar.sections.map { section in
            RuleEditorAccount(
                id: section.account.id, name: AccountText.name(of: section.account),
                usesLabels: section.account.usesLabels,
                mailboxes: MovePicker.labels(in: section, order: sidebar.order(of: section.id)))
        }
    }

    /// The rows of Settings › Rules: every account's rules, by account in
    /// sidebar order, then by position, each with its summary line.
    public var ruleRows: [RuleListRow] {
        var names: [Int64: String] = [:]
        for account in ruleEditorAccounts {
            for mailbox in account.mailboxes {
                if let mailboxID = mailbox.mailboxID {
                    names[mailboxID] = mailbox.title
                }
            }
        }
        return rules.rows(accountOrder: sidebar.accounts.map(\.id)) { names[$0] }
    }

    /// Switch a rule on or off at once (its row's toggle). A failure shows
    /// as a notice and the list is read again.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - enabled: The new state.
    public func setRuleEnabled(_ ruleID: Int64, enabled: Bool) async {
        let service: MailService = self.service
        if let index = rules.rules.firstIndex(where: { $0.id == ruleID }) {
            // Shown at once; the list is read again below either way.
            rules.rules[index].enabled = enabled
        }
        do {
            try await Background.run { try service.setRuleEnabled(ruleId: ruleID, enabled: enabled) }
        } catch {
            notice = "Could not change the rule: \(ErrorText.describe(error))"
        }
        await rules.load()
    }

    /// Remove a rule (its row's "Remove") once the changes given before it are
    /// made, and offer undo with the toast "Removed <name>". What is offered
    /// is the rule the store had, not the row. A failure shows as a notice.
    ///
    /// - Parameter ruleID: The rule.
    public func removeRule(_ ruleID: Int64) async {
        guard let rule = rules.rules.first(where: { $0.id == ruleID }) else {
            return
        }
        let service: MailService = self.service
        let rules: RulesModel = self.rules
        let removal: Result<RemovedRule?, Error> = await rules.inTurn(ofAccounts: [rule.accountId]) {
            do {
                let removed: RemovedRule? = try await Background.run { try service.removeRule(ruleId: ruleID) }
                rules.showRemoved(ruleID)
                return .success(removed)
            } catch {
                return .failure(error)
            }
        }.value
        switch removal {
        case .success(let removed?):
            undo.present(
                UndoOffer(
                    kind: .ruleRemoved(removed), label: RuleText.removed(removed.rule.name),
                    accountID: removed.rule.accountId))
        case .success(nil):
            // It was gone already.
            return
        case .failure(let error):
            notice = "Could not remove the rule: \(ErrorText.describe(error))"
        }
    }

    /// Undo a removal once the moves given before it are saved: the rule is
    /// back with the same content, after the rule it followed; the others keep
    /// the order they have now. A failure changes nothing and goes from the
    /// screen once an Undo works. In Settings it shows as "Couldn't save the
    /// rule", whose Retry is another Undo, if that can help; else as a notice.
    ///
    /// - Parameters:
    ///   - removed: The removed rule.
    ///   - offer: The action undone.
    ///   - isFromSettings: Whether that was asked for in the Settings window.
    /// - Returns: What became of it: `.refused` when the rule cannot be saved
    ///   any more (its folder is gone, say), `.failed` for any other error.
    func restoreRule(_ removed: RemovedRule, of offer: UndoOffer, isFromSettings: Bool = false) async -> UndoOutcome {
        let rule: RuleInfo = removed.rule
        let draft: RuleDraftInfo = RuleDraftInfo(
            accountId: rule.accountId, name: rule.name, enabled: rule.enabled, mode: rule.mode,
            conditions: rule.conditions, actions: rule.actions)
        let service: MailService = self.service
        let rules: RulesModel = self.rules
        let restored: Result<Void, Error> = await rules.inTurn(ofAccounts: [rule.accountId]) {
            do {
                let order: [Int64] = try await Background.run {
                    try service.restoreRule(ruleId: rule.id, draft: draft, before: removed.before)
                }
                rules.showStored(rule, order: order)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch restored {
        case .success:
            withdrawNotice(about: offer.id)
            withdrawErrorToast(about: offer.id)
            return .takenBack
        case .failure(let error):
            let text: String = "Could not bring the rule back: \(ErrorText.describe(error))"
            if case RuleError.Invalid = error {
                withdrawErrorToast(about: offer.id)
                report(text, about: offer.id)
                return .refused
            }
            if isFromSettings {
                showRuleNotSaved(about: offer.id) { [weak self] in
                    await self?.startUndo(of: offer, isFromSettings: true).value
                }
            } else {
                report(text, about: offer.id)
            }
            return .failed
        }
    }

    /// Show "Couldn't save the rule" in Settings; it takes the place of the one about moves.
    ///
    /// - Parameters:
    ///   - source: What failed, for `withdrawErrorToast(about:)`.
    ///   - retry: Tries again.
    private func showRuleNotSaved(about source: UUID, retry: @escaping @MainActor () async -> Void) {
        rules.refusedOrders = [:]
        showErrorToast(.mailRuleNotSaved, about: source, retry: retry)
    }

    /// Take "Couldn't save the rule" away when it is about an Undo that was
    /// dropped: its account or its folder is gone.
    func withdrawToastOfDroppedUndo() {
        guard let source = errorToastSource, rules.editor?.id != source,
            !undo.history.entries.contains(where: { $0.offer.id == source })
        else {
            return
        }
        withdrawErrorToast(about: source)
    }

    // MARK: The editor

    /// Counts the Inbox conversations a draft matches, off the main thread.
    private var ruleCounter: @Sendable (RuleDraftInfo) async -> UInt32? {
        let service: MailService = self.service
        return { draft in try? await Background.run { try service.countMatchingInInbox(draft: draft) } }
    }

    /// Open the editor on a new rule ("Add rule"), for the account new mail
    /// is written from. Does nothing without accounts.
    public func beginAddRule() {
        let accounts: [RuleEditorAccount] = ruleEditorAccounts
        guard let accountID = newMailAccount?.id ?? accounts.first?.id else {
            return
        }
        closeRuleEditor()
        rules.editor = RuleEditorModel(accounts: accounts, accountID: accountID, counter: ruleCounter)
    }

    /// Open the editor on a stored rule ("Edit", a double-click on its row).
    ///
    /// - Parameter ruleID: The rule.
    public func beginEditRule(_ ruleID: Int64) {
        guard let rule = rules.rules.first(where: { $0.id == ruleID }) else {
            return
        }
        closeRuleEditor()
        rules.editor = RuleEditorModel(editing: rule, accounts: ruleEditorAccounts, counter: ruleCounter)
    }

    /// Close the editor without saving (Cancel, Esc).
    public func cancelRuleEditor() {
        closeRuleEditor()
    }

    /// End the editing under way, if any, and with it the toast about its
    /// save: Retry belongs to the editor whose save failed.
    private func closeRuleEditor() {
        guard let editor = rules.editor else {
            return
        }
        editor.stopCounting()
        withdrawErrorToast(about: editor.id)
        rules.editor = nil
    }

    /// Save the editor's rule (Save, Return) once the changes given before it
    /// are made, and close the editor; the list shows what was saved also
    /// when it cannot be read. All it acts on is taken now, and the editor is
    /// locked until the save ends. With "Apply to mail already in the Inbox"
    /// on, the saved rule then runs on the Inbox, before any change of the
    /// account's rules given later. Cancel stops what has not begun: a save
    /// that still waits stores nothing, and after one the store has already
    /// been given nothing runs. A failure keeps the editor open and shows the
    /// error toast "Couldn't save the rule", whose Retry saves again; after
    /// Cancel it says nothing.
    public func saveRuleEditor() async {
        guard let editor = rules.editor, editor.canSave else {
            return
        }
        let draft: RuleDraftInfo = editor.draft
        let applies: Bool = editor.appliesToInbox
        let service: MailService = self.service
        editor.beginSaving()
        // A rule that changes accounts leaves the order of the one and joins that of the other.
        let accountIDs: Set<Int64> = Set([draft.accountId, editor.originalAccountID].compactMap { $0 })
        let run: Result<[RuleRun], Error>? = await rules.inTurn(ofAccounts: accountIDs) { [self] in
            guard rules.editor === editor, let saved = await store(draft, as: editor.ruleID) else {
                return nil
            }
            rules.showSaved(saved, as: draft)
            guard rules.editor === editor else {
                return nil
            }
            closeRuleEditor()
            guard applies else {
                return nil
            }
            // Still in its turn: the run reads the rule from the store.
            return await Background.value { Result { try service.applyRuleToInbox(ruleId: saved) } }
        }.value
        editor.endSaving()
        if let run {
            await inboxRunEnded(run, name: draft.name, accountID: draft.accountId)
        }
        guard rules.editor === editor else {
            return
        }
        showRuleNotSaved(about: editor.id) { [weak self, weak editor] in
            guard let self, let editor, self.rules.editor === editor else {
                return
            }
            await saveRuleEditor()
        }
    }

    /// Store a rule of the editor off the main thread.
    ///
    /// - Parameters:
    ///   - draft: The rule.
    ///   - ruleID: The stored rule it replaces; `nil` for a new one.
    /// - Returns: The rule's id; `nil` when the store refused it.
    private func store(_ draft: RuleDraftInfo, as ruleID: Int64?) async -> Int64? {
        let service: MailService = self.service
        return try? await Background.run {
            guard let ruleID else {
                return try service.createRule(draft: draft)
            }
            try service.updateRule(ruleId: ruleID, draft: draft)
            return ruleID
        }
    }

    // MARK: Running

    /// After a rule ran on everything in its account's Inbox: show the
    /// result, log it in Activity and send what the rule queued to the server.
    ///
    /// - Parameters:
    ///   - run: What it did, or why it could not run.
    ///   - name: Its name (for the log when the run failed).
    ///   - accountID: Its account.
    private func inboxRunEnded(_ run: Result<[RuleRun], Error>, name: String, accountID: Int64) async {
        switch run {
        case .success(let runs):
            await rulesRan(runs, accountID: accountID, refreshes: true)
        case .failure(let error):
            activity.record(
                ActivityEvents.ruleRunFailed(
                    name: name, message: ErrorText.describe(error), accountID: accountID,
                    accountName: accountName(accountID) ?? "", now: Date()))
        }
    }

    /// After an account's rules ran outside a sync round (a live update, or
    /// "apply to mail already in the Inbox"): log what they did and, when a
    /// rule changed mail, deliver the queued actions now, since nothing else
    /// sends them before the next round.
    ///
    /// - Parameters:
    ///   - runs: What each rule did.
    ///   - accountID: The account.
    ///   - refreshes: Whether to read the lists again first (a live update has done so already).
    func rulesRan(_ runs: [RuleRun], accountID: Int64, refreshes: Bool) async {
        let acted: Bool = runs.contains { $0.acted > 0 }
        if refreshes && acted {
            await refreshLive()
        }
        logRuleRuns(runs, accountID: accountID)
        if acted {
            delivery.deliver(accountID)
        }
    }

    /// Write the Activity lines of a run of an account's rules.
    ///
    /// - Parameters:
    ///   - runs: What each rule did.
    ///   - accountID: The account.
    func logRuleRuns(_ runs: [RuleRun], accountID: Int64) {
        for entry in ActivityEvents.ruleRuns(
            runs, accountID: accountID, accountName: accountName(accountID) ?? "", now: Date())
        {
            activity.record(entry)
        }
    }
}
