import Foundation
import ShideCore

/// Accounts in Settings: editing details and removing an account.
extension AppModel {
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
            accountID: account.id, email: account.email, displayName: account.displayName, signature: account.signature,
            signatureDebounce: signatureDebounce
        ) { [weak self] id, name, signature in
            await self?.updateAccount(id, displayName: name, signature: signature)
        }
    }

    /// Save an account's display name and signature, then reload the lists so
    /// the name shows everywhere. A failure keeps the old values in the core.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - displayName: The display name.
    ///   - signature: The signature.
    func updateAccount(_ accountID: Int64, displayName: String, signature: String) async {
        let service: MailService = self.service
        _ = try? await Background.run {
            try service.updateAccount(accountId: accountID, displayName: displayName, signature: signature)
        }
        await sidebar.load()
    }

    /// The status shown for an account in Settings.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - now: The current time.
    /// - Returns: The status, or `nil`.
    public func accountStatus(_ accountID: Int64, now: Date = Date()) -> AccountStatus? {
        let refused: Bool = sync.signInFailedAccounts.contains(accountID) || push.states[accountID] == .loginFailed
        return AccountText.status(signInFailed: refused, lastSynced: sync.lastSynced[accountID], now: now)
    }

    /// Remove an account from this Mac: stop its live updates, delete its
    /// local mail in the core, delete its secret from the Keychain, forget its
    /// preferences, close its mail tabs and reload the lists. The server is
    /// untouched. With no account left, the app shows its no-account state and
    /// opens onboarding.
    ///
    /// - Parameter accountID: The account.
    /// - Throws: The core's error; nothing is changed then.
    public func removeAccount(_ accountID: Int64) async throws {
        guard let section = sidebar.sections.first(where: { $0.id == accountID }) else {
            return
        }
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        let email: String = section.account.email
        let mailboxes: Set<Int64> = Set(section.mailboxes.map(\.id))
        await push.stop(accountID)
        _ = try await Background.run { try service.removeAccount(accountId: accountID) }
        _ = try? await Background.run { try secrets.remove(for: email) }
        sync.forget(accountID)
        notificationSettings.forget(accountID)
        sidebar.forgetExpansion(accountID)
        for tab in tabs.tabs where tab.reader.state.row?.mailboxId.map(mailboxes.contains) == true {
            tabs.close(tab)
        }
        await sidebar.load()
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
