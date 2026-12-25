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
    /// whose editor closed meanwhile is kept or goes like the others.
    ///
    /// - Parameter keepsDrafts: Whether the open drafts go to the account the dialog names.
    /// - Returns: How it ended; nothing happens without an open dialog.
    @discardableResult
    public func confirmRemoval(keepsDrafts: Bool = false) async -> RemovalOutcome {
        guard let asked = settings.removalRequest else {
            return .notRemoved
        }
        // A box just left may turn out to hold what it could not save.
        await compose.closingFinished()
        await sendsStarted(from: asked.accountID)
        guard settings.removalRequest == asked else {
            return .notRemoved
        }
        let held: [ComposeModel] = settings.namedEditors[asked.accountID] ?? []
        let now: RemovalRequest = removalRequest(for: asked.accountID, named: held)
        guard asked.covers(now), !keepsDrafts || now.keeper?.accountID == asked.keeper?.accountID else {
            ask(now)
            return .notRemoved
        }
        if keepsDrafts, let keeper = asked.keeper {
            return await removeKeepingDrafts(asked, held: held, in: keeper.accountID)
        }
        return await remove(asked.accountID, drafts: .delete(Set(asked.drafts.map(\.id))), held: held)
    }

    /// Remove an account whose named drafts go to another one. Those whose
    /// editors have closed are read from the store first; when that cannot
    /// be done nothing is removed.
    ///
    /// - Parameters:
    ///   - asked: What the dialog asked.
    ///   - held: The editors of the drafts it named.
    ///   - keeper: The account that keeps them.
    /// - Returns: How it ended.
    private func removeKeepingDrafts(
        _ asked: RemovalRequest, held: [ComposeModel], in keeper: Int64
    ) async -> RemovalOutcome {
        let closed: [ComposeModel] = held.filter(isClosedDraft)
        let reopened: [ComposeModel]
        do {
            reopened = try await reopenWithoutWindow(closed, of: asked.accountID)
        } catch {
            settings.removalEnded(failure(removing: asked.accountID), of: asked.accountID)
            return .failed
        }
        let named: [ComposeModel] = held.filter { editor in !closed.contains { $0 === editor } } + reopened
        let ids: Set<UUID> = Set(named.map(\.id))
        let now: RemovalRequest = removalRequest(for: asked.accountID, named: named)
        guard now.drafts.allSatisfy({ ids.contains($0.id) }) else {
            // Another draft was opened while they were read.
            letGo(of: reopened)
            ask(removalRequest(for: asked.accountID, named: held))
            return .notRemoved
        }
        let outcome: RemovalOutcome = await remove(asked.accountID, drafts: .move(ids, to: keeper), held: named)
        letGo(of: reopened)
        return outcome
    }

    /// Try the failed removal again (the banner's Retry). With open drafts
    /// of the account the dialog asks about them again.
    ///
    /// - Returns: How it ended.
    @discardableResult
    public func retryRemoval() async -> RemovalOutcome {
        guard let accountID = settings.removalFailure?.accountID else {
            return .failed
        }
        let request: RemovalRequest = removalRequest(for: accountID, named: settings.namedEditors[accountID] ?? [])
        guard request.drafts.isEmpty else {
            ask(request)
            return .notRemoved
        }
        return await remove(accountID, drafts: .delete([]))
    }

    /// Remove an account and record the outcome in the Settings model.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - drafts: What becomes of its open drafts.
    ///   - held: The editors of the drafts the dialog named.
    /// - Returns: How it ended.
    private func remove(_ accountID: Int64, drafts: RemovedDrafts, held: [ComposeModel] = []) async -> RemovalOutcome {
        let failure: RemovalFailure = failure(removing: accountID)
        do {
            try await removeAccount(accountID, drafts: drafts, held: held)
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
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signatureDebounce: Wait after the last signature edit before saving.
    /// - Returns: The editor.
    public func accountEditor(for accountID: Int64, signatureDebounce: Duration = .milliseconds(800)) -> AccountEditor? {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return nil
        }
        return AccountEditor(
            accountID: account.id, email: account.email, label: account.label, displayName: account.displayName,
            signature: account.signature, signatureDebounce: signatureDebounce,
            saveLabel: { [weak self] id, label in
                await self?.setAccountLabel(id, label: label) ?? false
            },
            save: { [weak self] id, name, signature in
                await self?.updateAccount(id, displayName: name, signature: signature) ?? false
            })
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

    /// Store an account's signature choices, then reload the accounts so
    /// new drafts follow them. A failure keeps the old choices and shows the
    /// "Couldn't save the signature" banner in the account's details, whose
    /// Retry stores the same choices again.
    ///
    /// - Parameters:
    ///   - choices: A switch each for new mail, replies and forwards, and the
    ///     place in a reply or forward.
    ///   - accountID: The account.
    /// - Returns: Whether the core stored them.
    @discardableResult
    public func setSignatureChoices(_ choices: SignatureChoices, for accountID: Int64) async -> Bool {
        let service: MailService = self.service
        do {
            try await Background.run { try service.setSignatureOptions(accountId: accountID, options: choices) }
        } catch {
            settings.signatureChoicesFailure = SignatureChoicesFailure(accountID: accountID, choices: choices)
            return false
        }
        settings.signatureChoicesFailure = nil
        await sidebar.load()
        return true
    }

    /// Change one of an account's signature choices (a switch, or the place).
    ///
    /// - Parameters:
    ///   - accountID: The account; nothing happens when it is unknown.
    ///   - change: Edits the account's current choices.
    public func changeSignatureChoices(of accountID: Int64, _ change: (inout SignatureChoices) -> Void) async {
        guard var choices = sidebar.accounts.first(where: { $0.id == accountID })?.signatureChoices else {
            return
        }
        change(&choices)
        await setSignatureChoices(choices, for: accountID)
    }

    /// Store the signature choices that failed again (the banner's Retry).
    public func retrySignatureChoices() async {
        guard let failure = settings.signatureChoicesFailure else {
            return
        }
        await setSignatureChoices(failure.choices, for: failure.accountID)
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
    /// for the first and ends as it does.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - drafts: What the user chose for its open drafts; one that is not
    ///     named stays open, without an account.
    ///   - held: The editors of the drafts that were named, which may close meanwhile.
    /// - Throws: The core's error; nothing is changed then.
    func removeAccount(
        _ accountID: Int64, drafts: RemovedDrafts = .delete([]), held: [ComposeModel] = []
    ) async throws {
        if let removal = accountRemovals[accountID] {
            try await removal.value
            return
        }
        let removal: Task<Void, Error> = Task { @MainActor in
            try await self.performRemoval(of: accountID, drafts: drafts, held: held)
        }
        accountRemovals[accountID] = removal
        defer { accountRemovals[accountID] = nil }
        try await removal.value
    }

    /// The body of `removeAccount`. It begins once a sign-in with the
    /// account's address that is being stored is settled, and one begun
    /// later waits until the account's own is deleted (`LeftSecrets`). First nothing new may start for the
    /// account (a round, a delivery pass, a send, live updates) and what its
    /// running work reports is dropped (no failure, Activity entry or
    /// notification); the core's removal stops that work and waits for it
    /// before deleting, then the app deletes or moves the account's open
    /// drafts as the user chose (`settleDrafts`), waits for its own side of the work, and lets
    /// go of what it keeps for the account (its secret, "New mail from",
    /// the Activity filter, sync state, undo offers, notification settings,
    /// sidebar expansion, tabs, the rule editor). Account ids are never
    /// issued twice, so whatever still holds the id afterwards names no
    /// account. A failed removal lets the account work again.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - drafts: What becomes of its open drafts.
    ///   - held: The editors of the drafts that were named.
    /// - Throws: The core's error; nothing is changed then.
    private func performRemoval(of accountID: Int64, drafts: RemovedDrafts, held: [ComposeModel]) async throws {
        guard let section = sidebar.sections.first(where: { $0.id == accountID }) else {
            return
        }
        let service: MailService = self.service
        let account: AccountInfo = section.account
        let mailboxes: Set<Int64> = Set(section.mailboxes.map(\.id))
        await leftSecrets.beginRemoval(account.email)
        let round: Task<Void, Never>? = sync.beginRemoval(accountID)
        let pass: Task<Void, Never>? = delivery.beginRemoval(accountID)
        push.beginRemoval(accountID)
        do {
            _ = try await Background.run { try service.removeAccount(accountId: accountID) }
        } catch {
            sync.endRemoval(accountID)
            delivery.endRemoval(accountID)
            push.endRemoval(accountID)
            leftSecrets.cancelRemoval(account.email)
            throw error
        }
        await settleDrafts(ofRemoved: accountID, mailboxes: mailboxes, chosen: drafts, held: held)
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
        notificationSettings.forget(accountID)
        sidebar.forgetExpansion(accountID)
        for tab in conversationTabs where tab.reader.state.row?.mailboxId.map(mailboxes.contains) == true {
            closeDetached(tab)
        }
        await sidebar.load()
        // The account's rules went with it.
        cancelRuleEditor()
        await rules.load()
        settings.validate(accounts: sidebar.accounts.map(\.id))
        if sidebar.sections.isEmpty {
            sidebar.select(nil)
            reader.clear()
            await list.show(.none)
            beginOnboarding()
        } else if let selected = sidebar.selectedMailboxID, mailboxes.contains(selected), let fallback = sidebar.defaultSelection {
            await select(fallback)
        } else {
            await refreshAfterChange()
        }
        refreshBadge()
    }
}
