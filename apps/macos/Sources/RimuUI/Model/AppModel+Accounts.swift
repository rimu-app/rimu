import Foundation
import RimuCore

/// How a removal from Settings ended.
public enum RemovalOutcome: Equatable, Sendable {
    /// The account was removed; others remain.
    case removed
    /// The last account was removed: Settings closes and onboarding shows.
    case removedLast
    /// The removal failed; nothing changed (the banner offers Retry).
    case failed
    /// Nothing was removed: the dialog asks again, about a draft it did not
    /// name before, or it was cancelled meanwhile.
    case notRemoved
}

/// Accounts in Settings: editing details and removing an account.
extension AppModel {
    /// The user's own addresses, every account's own and aliases, lower-cased: their messages read "You".
    public var ownAddresses: Set<String> {
        SenderAddresses.own(sidebar.accounts)
    }

    /// "Remove account…": open the Remove dialog, which names the account's open drafts.
    ///
    /// - Parameter accountID: The account.
    public func askToRemove(_ accountID: Int64) {
        ask(removalRequest(for: accountID))
    }

    /// Remove the account the Remove dialog asks about ("Remove", "Keep
    /// Draft in <Account>"). An answer counts only for the drafts the dialog
    /// named: with another one open by now it asks again, and so it does
    /// when the account to keep them is another one by now. A draft it named
    /// whose editor closed meanwhile is kept or goes like the others. Cancel
    /// counts until the core's removal starts (`answer`).
    ///
    /// - Parameter keepsDrafts: Whether the open drafts go to the account the dialog names.
    /// - Returns: How it ended; nothing happens without an open dialog.
    @discardableResult
    public func confirmRemoval(keepsDrafts: Bool = false) async -> RemovalOutcome {
        guard let asked = settings.removalRequest else {
            return .notRemoved
        }
        let question: Int = settings.removalQuestion
        // A box just left may turn out to hold what it could not save.
        await compose.closingFinished()
        await sendsStarted(from: asked.accountID)
        return await remove(asked.accountID) { self.answer(to: asked, question: question, keepsDrafts: keepsDrafts) }
    }

    /// Try the failed removal again (the banner's Retry). With open drafts
    /// of the account, or when it was asked about drafts before, the dialog
    /// asks again: only its answer decides about a draft.
    ///
    /// - Returns: How it ended.
    @discardableResult
    public func retryRemoval() async -> RemovalOutcome {
        guard let accountID = settings.removalFailure?.accountID else {
            return .failed
        }
        return await remove(accountID) {
            let request: RemovalRequest = self.removalRequest(for: accountID)
            guard request.drafts.isEmpty, self.settings.namedDrafts.named(for: accountID).isEmpty else {
                self.ask(request)
                return nil
            }
            return .delete
        }
    }

    /// Remove an account and record the outcome in the Settings model.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - decide: What becomes of its named drafts (`removeAccount`).
    /// - Returns: How it ended.
    private func remove(_ accountID: Int64, decide: @escaping @MainActor () -> RemovedDrafts?) async -> RemovalOutcome {
        let failure: RemovalFailure = failure(removing: accountID)
        do {
            try await removeAccount(accountID, decide: decide)
        } catch is RemovalNotConfirmed {
            return .notRemoved
        } catch {
            settings.removalEnded(failure, of: accountID)
            return .failed
        }
        settings.removalEnded(nil, of: accountID)
        return sidebar.accounts.isEmpty ? .removedLast : .removed
    }

    /// The banner for an account that could not be removed.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The failure, with the account's name while it is known.
    private func failure(removing accountID: Int64) -> RemovalFailure {
        RemovalFailure(
            accountID: accountID, name: sidebar.accounts.first { $0.id == accountID }.map(AccountText.name(of:)) ?? "")
    }

    /// An editor for an account's details, or `nil` for an unknown account.
    /// While the account's last editor has a save under way, or text that is
    /// not stored, that one is returned: the fields go on from what was typed
    /// last, and one editor orders all saves of the account.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signatureDebounce: Wait after the last signature edit before a new editor saves.
    /// - Returns: The editor.
    public func accountEditor(for accountID: Int64, signatureDebounce: Duration = .milliseconds(800)) -> AccountEditor? {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return nil
        }
        if let last = accountEditors[accountID], !last.isStored {
            return last
        }
        let editor: AccountEditor = AccountEditor(
            accountID: account.id, email: account.email, label: account.label, displayName: account.displayName,
            signature: account.signature, signatureDebounce: signatureDebounce,
            saveLabel: { [weak self] id, label in
                await self?.setAccountLabel(id, label: label) ?? false
            },
            save: { [weak self] id, name, signature in
                await self?.updateAccount(id, displayName: name, signature: signature) ?? false
            })
        accountEditors[accountID] = editor
        return editor
    }

    /// Save an account's label, then reload the lists so it shows everywhere
    /// the account is named. A failure keeps the old label in the core.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - label: The label (empty for none).
    /// - Returns: Whether the core saved it.
    func setAccountLabel(_ accountID: Int64, label: String) async -> Bool {
        let service: MailService = self.service
        do {
            try await Background.run {
                try service.setAccountLabel(accountId: accountID, label: label)
            }
        } catch {
            return false
        }
        await sidebar.load()
        return true
    }

    /// Save an account's display name and signature, then reload the lists so
    /// the name shows where it is used. A failure keeps the old values in the core.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - displayName: The display name.
    ///   - signature: The signature.
    /// - Returns: Whether the core saved them.
    func updateAccount(_ accountID: Int64, displayName: String, signature: String) async -> Bool {
        let service: MailService = self.service
        do {
            try await Background.run {
                try service.updateAccount(accountId: accountID, displayName: displayName, signature: signature)
            }
        } catch {
            return false
        }
        await sidebar.load()
        return true
    }

    /// Change some of an account's signature choices (a switch, or the
    /// place), once the changes asked for before it are stored, and reload the
    /// accounts so new drafts follow them. On a failure the old choices stay.
    ///
    /// - Parameters:
    ///   - accountID: The account; nothing happens when it is unknown.
    ///   - change: Sets the choices to change.
    public func changeSignatureChoices(of accountID: Int64, _ change: (inout SignatureEdit) -> Void) async {
        var edit: SignatureEdit = SignatureEdit()
        change(&edit)
        let asked: SignatureEdit = edit
        await signatureChoiceSaves.inTurn { await self.store(asked, for: accountID) }
    }

    /// Make a failed change of an account's signature choices again (the
    /// banner's Retry). What a newer change set meanwhile is left out.
    ///
    /// - Parameters:
    ///   - edit: The failed change the banner shows.
    ///   - accountID: The account.
    public func retrySignatureChoices(_ edit: SignatureEdit, of accountID: Int64) async {
        await signatureChoiceSaves.inTurn {
            guard let failed = self.settings.failedSignatureEdits[accountID] else {
                return
            }
            await self.store(edit.common(with: failed), for: accountID)
        }
    }

    /// Store a change of an account's signature choices as they are stored
    /// now, which the sidebar may not have read yet (`changeSignatureChoices`).
    /// What fails is noted for the account until it, or a newer change of the
    /// same choice, is stored.
    ///
    /// - Parameters:
    ///   - edit: The change.
    ///   - accountID: The account; nothing happens when it is unknown.
    private func store(_ edit: SignatureEdit, for accountID: Int64) async {
        guard !edit.isEmpty else {
            return
        }
        let service: MailService = self.service
        do {
            try await Background.run {
                guard let account = try service.accounts().first(where: { $0.id == accountID }) else {
                    return
                }
                let choices: SignatureChoices = edit.applied(to: account.signatureChoices)
                try service.setSignatureOptions(accountId: accountID, options: choices)
            }
        } catch {
            if sidebar.accounts.contains(where: { $0.id == accountID }) {
                let failed: SignatureEdit = settings.failedSignatureEdits[accountID] ?? SignatureEdit()
                settings.failedSignatureEdits[accountID] = failed.followed(by: edit)
            }
            return
        }
        if let left = settings.failedSignatureEdits[accountID]?.without(edit) {
            settings.failedSignatureEdits[accountID] = left.isEmpty ? nil : left
        }
        await sidebar.load()
    }

    /// The status shown for an account in Settings, from the sync coordinator
    /// and live updates: a refused sign-in (either), a running round, no
    /// connection (the last round, or a dropped live connection), another
    /// failure of the last round, or the time of the last successful sync.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - now: The current time.
    /// - Returns: The status.
    public func accountStatus(_ accountID: Int64, now: Date = Date()) -> AccountStatus {
        let failure: SyncFailure? = sync.failures[accountID]
        let pushOffline: Bool
        switch push.states[accountID] {
        case .disconnected, .connecting:
            pushOffline = true
        case .live, .loginFailed, .none:
            pushOffline = false
        }
        let facts: AccountSyncFacts = AccountSyncFacts(
            signInFailed: sync.signInFailedAccounts.contains(accountID) || push.states[accountID] == .loginFailed,
            isSyncing: sync.syncingAccounts.contains(accountID),
            isOffline: failure == .offline || pushOffline,
            failed: failure.map(Self.isOtherFailure) ?? false,
            lastSynced: sync.lastSynced[accountID]
        )
        return AccountText.status(facts, now: now)
    }

    /// Whether a failure is shown as "Sync failed" (not sign-in, not offline).
    ///
    /// - Parameter failure: The failure.
    /// - Returns: `true` for a missing secret or another error.
    static func isOtherFailure(_ failure: SyncFailure) -> Bool {
        switch failure {
        case .signIn, .offline:
            return false
        case .missingSecret, .other:
            return true
        }
    }

    /// Remove an account from this Mac: stop its live updates, delete its
    /// local mail in the core (and so in Spotlight), delete its secret from the Keychain, forget its
    /// preferences, close its mail tabs and reload the lists. The server is
    /// untouched. With no account left, the app shows its no-account state and
    /// opens onboarding. Asked again while it runs, the second request waits
    /// for the first and ends as it does, unless the first one's answer was taken back.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - decide: Asked once, when nothing is waited for any more before the
    ///     core's removal: what becomes of the drafts the user was asked
    ///     about, or `nil` to remove nothing. One that is open, or was written
    ///     meanwhile, and was not asked about stays, without an account.
    /// - Throws: `RemovalNotConfirmed`, or the core's error; nothing is changed then.
    func removeAccount(
        _ accountID: Int64, decide: @escaping @MainActor () -> RemovedDrafts? = { .delete }
    ) async throws {
        while let running = accountRemovals[accountID] {
            do {
                try await running.value
                return
            } catch is RemovalNotConfirmed {
                // That answer was taken back; this one still counts.
            }
        }
        let removal: Task<Void, Error> = Task { @MainActor in
            // Before whoever waits goes on.
            defer {
                self.accountRemovals[accountID] = nil
                self.settings.namedDrafts.letGoOfWritten(accountID)
            }
            try await self.performRemoval(of: accountID, decide: decide)
            await self.settleWritten(ofRemoved: accountID)
            await self.openLeftDrafts()
        }
        accountRemovals[accountID] = removal
        try await removal.value
    }

    /// The body of `removeAccount`. It begins once a sign-in with the
    /// account's address that is being stored is settled, and one begun
    /// later waits until the account's own is deleted (`LeftSecrets`). Then the
    /// user's answer is read. First nothing new may start for the
    /// account (a round, a delivery pass, a send, live updates) and what its
    /// running work reports is dropped (no failure, Activity entry or
    /// notification); the core's removal stops that work and waits for it
    /// before deleting, then the app takes in the messages that were not sent
    /// (`takeIn`), deletes or moves the account's open
    /// drafts as the user chose (`settleDrafts`), waits for its own side of the work, and lets
    /// go of what it keeps for the account (its secret, "New mail from",
    /// the Activity filter, sync state, undo offers, notification settings,
    /// sidebar expansion, tabs, the rule editor, its details' editor). Account ids are never
    /// issued twice, so whatever still holds the id afterwards names no
    /// account. A failed removal lets the account work again.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - decide: What becomes of the drafts asked about; `nil` to remove nothing.
    /// - Throws: `RemovalNotConfirmed`, or the core's error; nothing is changed then.
    private func performRemoval(of accountID: Int64, decide: @MainActor () -> RemovedDrafts?) async throws {
        guard let section = sidebar.sections.first(where: { $0.id == accountID }) else {
            return
        }
        let service: MailService = self.service
        let account: AccountInfo = section.account
        let mailboxes: Set<Int64> = Set(section.mailboxes.map(\.id))
        await leftSecrets.beginRemoval(account.email)
        // The last look: from here to the core's removal nothing is waited for.
        guard let drafts = decide() else {
            leftSecrets.cancelRemoval(account.email)
            throw RemovalNotConfirmed()
        }
        let round: Task<Void, Never>? = sync.beginRemoval(accountID)
        let pass: Task<Void, Never>? = delivery.beginRemoval(accountID)
        push.beginRemoval(accountID)
        // What has begun is not named by the dialog; what begins from here on is noted then.
        compose.storingEditors.forEach(noteWritten)
        holdTakenBack(of: accountID)
        let saved: (kept: [Int64], deleted: [Int64]) = savedDrafts(of: accountID, chosen: drafts)
        let removed: RemovedAccount
        do {
            removed = try await Background.run {
                try service.removeAccount(accountId: accountID, keptDrafts: saved.kept, deletedDrafts: saved.deleted)
            }
        } catch {
            sync.endRemoval(accountID)
            delivery.endRemoval(accountID)
            push.endRemoval(accountID)
            leftSecrets.cancelRemoval(account.email)
            throw error
        }
        compose.noteLeft(removed.drafts)
        await takeIn(removed, of: account)
        await settleDrafts(ofRemoved: accountID, mailboxes: mailboxes, chosen: drafts)
        await round?.value
        await pass?.value
        if let error = await leftSecrets.delete(account.email) {
            activity.record(
                ActivityEvents.secretNotDeleted(
                    accountName: AccountText.name(of: account), reason: ErrorText.describe(error), now: Date()))
        }
        spotlight.schedule()
        if general.newMailAccountID == accountID {
            // "New mail from" falls back to the first remaining account.
            general.newMailAccountID = nil
        }
        if activity.accountFilter == accountID {
            // An Activity filter on the removed account shows all accounts again.
            activity.accountFilter = nil
        }
        sync.forget(accountID)
        undo.forget(accountID: accountID)
        withdrawToastOfDroppedUndo()
        notificationSettings.forget(accountID)
        sidebar.forgetExpansion(accountID)
        for tab in conversationTabs where tab.reader.state.row?.mailboxId.map(mailboxes.contains) == true {
            closeDetached(tab)
        }
        await sidebar.load()
        accountEditors[accountID] = nil
        settings.failedSignatureEdits[accountID] = nil
        // From here on nothing is opened for the account; what was since the drafts were settled is settled now.
        await settleDrafts(ofRemoved: accountID, mailboxes: mailboxes, chosen: drafts)
        await outbox.refresh()
        // The account's rules went with it.
        cancelRuleEditor()
        forgetRefusedRuleOrder(ofAccount: accountID)
        await rules.load()
        settings.validate(accounts: sidebar.accounts.map(\.id))
        if sidebar.sections.isEmpty {
            sidebar.select(nil)
            reader.clear()
            await list.show(.none)
            beginOnboarding()
        } else if let selected = sidebar.selectedMailboxID, mailboxes.contains(selected), let fallback = sidebar.defaultSelection {
            // Nobody chose it: a mail tab stays in front.
            await select(fallback, revealsMailboxTab: false)
        } else {
            await refreshAfterChange()
        }
        refreshBadge()
    }
}
