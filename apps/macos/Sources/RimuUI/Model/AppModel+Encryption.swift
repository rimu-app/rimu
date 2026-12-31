import Foundation
import RimuCore

/// The user's own keys for encrypted mail (Settings › Accounts ›
/// Encryption), the choice to search encrypted mail (Settings › General)
/// and "Add Key…" in the reader.
extension AppModel {
    /// At launch, before any mail is shown: hand each account's stored
    /// OpenPGP key to the core, let it read the Keychain's S/MIME
    /// certificates (the packaged app only) and read what it holds; then,
    /// in the background, bring lists and search in line with the keys.
    func prepareEncryption() async {
        let service: MailService = self.service
        let store: PgpKeyStore = self.pgpKeys
        let loaded: EncryptionSnapshot? = try? await Background.run {
            let accounts: [AccountInfo] = try Self.handOverCredentials(to: service, from: store)
            return EncryptionSnapshot.read(from: service, accounts: accounts)
        }
        if let loaded {
            apply(loaded)
        }
        relistEncryptedMailInBackground()
    }

    /// Hand the core what it signs and opens mail with, and tell it how
    /// the reading went: each account's stored PGP key, and the Keychain's
    /// S/MIME certificates (the packaged app) or the fact that this run
    /// has none. A key store that could not be read is reported as such,
    /// so the core does not take "no key" for settled and let mail that
    /// should be signed go unsigned. The keys are read and published with
    /// no import or removal in between (`PgpKeyStore.withKeysUnchanged`).
    /// Blocks; call off the main thread.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - store: Where the PGP keys are kept.
    /// - Returns: The accounts the keys were read for: the ones there are
    ///   when the reading starts, listed inside the same step, so a
    ///   handover that waited for another one never works from a list
    ///   made before an account was added (and drops that account's key).
    /// - Throws: When the accounts cannot be listed; nothing is handed
    ///   over then, and the core keeps what it has.
    @discardableResult
    nonisolated static func handOverCredentials(to service: MailService, from store: PgpKeyStore) throws -> [AccountInfo] {
        // Read and published as one step with respect to an import or a
        // removal: a batch read before such a change never replaces it.
        let accounts: [AccountInfo] = try store.withKeysUnchanged {
            let accounts: [AccountInfo] = try service.accounts()
            // By id: two accounts whose addresses differ only in case
            // are two accounts to the core, each read (or not) by itself.
            var accountsRead: [Int64] = []
            var keys: [StoredPgpSecret] = []
            for account in accounts {
                do {
                    if let key = try store.key(for: account.email) {
                        keys.append(StoredPgpSecret(accountId: account.id, secret: key))
                    }
                    accountsRead.append(account.id)
                } catch {
                    // Left out: the core does not take this account for read.
                }
            }
            // The keys go over together with the accounts they were read
            // for. Stored bytes the core cannot take as a key make the
            // lookup incomplete there, and so does an account that is not
            // named: one whose store failed, or one added since.
            _ = service.setPgpSecretKeys(keys: keys, accountsRead: accountsRead)
            return accounts
        }
        if store.readsKeychainCertificates {
            _ = service.loadKeychainIdentities()
        } else {
            service.useNoKeychainIdentities()
        }
        return accounts
    }

    /// Read the keys and certificates again and bring what is shown in
    /// line: before a message that could not be signed is tried again, so
    /// a certificate that was added or replaced, or a Keychain that was
    /// locked at launch, is picked up without a restart; and after an
    /// account was added, whose key store nobody has read yet (a key kept
    /// from an earlier time the account was here signs from its first
    /// message, and until its store is read the core does not take the
    /// account to have none).
    func rereadCredentials() async {
        let service: MailService = self.service
        let store: PgpKeyStore = self.pgpKeys
        let loaded: EncryptionSnapshot? = try? await Background.run {
            let accounts: [AccountInfo] = try Self.handOverCredentials(to: service, from: store)
            return EncryptionSnapshot.read(from: service, accounts: accounts)
        }
        if let loaded {
            apply(loaded)
        }
    }

    /// The Encryption block of an account in Settings › Accounts came on
    /// screen: read the certificates and what the core holds again, every
    /// time, whatever is shown already. A certificate replaced since
    /// launch, or a first one for an account that has a PGP key, shows
    /// and signs without a restart.
    public func encryptionSettingsShown() async {
        await reloadEncryption()
    }

    /// Read again what the core holds for every account (when the Accounts
    /// settings open, after a key changed, or an account was added). The
    /// packaged app reads the Keychain's certificates again first, so one
    /// that was added or replaced since launch shows and signs.
    func reloadEncryption() async {
        let service: MailService = self.service
        let accounts: [AccountInfo] = sidebar.accounts
        let readsKeychain: Bool = pgpKeys.readsKeychainCertificates
        let loaded: EncryptionSnapshot? = await Background.value {
            if readsKeychain {
                _ = service.loadKeychainIdentities()
            }
            return EncryptionSnapshot.read(from: service, accounts: accounts)
        }
        if let loaded {
            apply(loaded)
        }
    }

    /// Publish what the core holds.
    ///
    /// - Parameter snapshot: The keys, certificates and search choice.
    private func apply(_ snapshot: EncryptionSnapshot) {
        encryption.keys = snapshot.keys
        encryption.certificates = snapshot.certificates
        encryption.searchesEncryptedMail = snapshot.searchesEncryptedMail
        encryption.signing = snapshot.signing
        refreshSigningOfOpenDrafts()
    }

    /// Have every open draft (compose windows and the quick replies of the
    /// mailbox tab, the mail tabs and a message window) ask again whether
    /// it will be signed and whose keys it can be encrypted to, after an account's choice or the user's keys
    /// changed.
    func refreshSigningOfOpenDrafts() {
        for draft in openDrafts {
            draft.refreshSigning()
            draft.refreshEncryption()
        }
    }

    /// Give every open draft the accounts as they are now and have it ask
    /// again whether it will be signed, after an account's sending
    /// addresses changed (a new default, an alias added or removed). A
    /// draft resolves its From address as the store does when it sends
    /// (the chosen address if the account still has it, else the
    /// default), so with fresh accounts the From line, the mark and what
    /// goes out agree.
    func refreshSendersOfOpenDrafts() {
        let accounts: [AccountInfo] = sidebar.accounts
        for draft in openDrafts {
            draft.accounts = accounts
            draft.refreshSigning()
            draft.refreshEncryption()
        }
    }

    /// Choose how an account signs the mail it sends ("Sign outgoing
    /// mail"): store the choice and show it. Mail already in the Outbox
    /// keeps what it was queued with; open drafts show their mark anew.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signing: The way; `nil` for off.
    public func setSignOutgoing(for accountID: Int64, _ signing: OutgoingSigning?) async {
        let service: MailService = self.service
        do {
            try await Background.run { try service.setSignOutgoing(accountID: accountID, signing: signing) }
            encryption.signing[accountID] = signing
            refreshSigningOfOpenDrafts()
        } catch {
            notice = "Could not save the setting"
        }
    }

    /// Bring lists and search in line with the keys, off the main thread,
    /// and refresh what is shown when anything is listed differently.
    func relistEncryptedMailInBackground() {
        let service: MailService = self.service
        Task { [weak self] in
            let changed: UInt64 = (try? await Background.run { try service.relistEncryptedMail() }) ?? 0
            if changed > 0 {
                await self?.refreshAfterChange()
            }
        }
    }

    /// "Generate": make a key for the account, keep it and hand it to the core.
    ///
    /// - Parameter accountID: The account.
    public func generatePgpKey(for accountID: Int64) async {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let service: MailService = self.service
        let name: String = account.displayName
        let email: String = account.email
        let key: NewPgpKey? = try? await Background.run { service.generatePgpKey(name: name, email: email) }
        guard let key else {
            notice = "Could not make a key"
            return
        }
        await keep(key, for: account)
    }

    /// "Import…": ask for a key file and keep its key; a locked key opens
    /// the passphrase dialog first.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - panels: The file panels.
    public func importPgpKey(for accountID: Int64, panels: KeyPanels) async {
        guard let url = await panels.chooseFile() else {
            return
        }
        guard let bytes = try? await Background.run({ try Data(contentsOf: url) }) else {
            notice = "Could not read the file"
            return
        }
        await importPgpKey(bytes: bytes, passphrase: nil, for: accountID)
    }

    /// Import of the passphrase dialog (Import, Return when enabled): a
    /// wrong passphrase keeps the dialog open and shows the notice. Cancel
    /// while the key is read keeps nothing.
    public func submitPgpImport() async {
        guard let form = encryption.importForm, form.canImport else {
            return
        }
        await importPgpKey(bytes: form.bytes, passphrase: form.passphrase, for: form.accountID, from: form.id)
    }

    /// Close the passphrase dialog (Cancel, Esc).
    public func cancelPgpImport() {
        encryption.importForm = nil
    }

    /// Read a key from a file's bytes and keep it for an account.
    ///
    /// - Parameters:
    ///   - bytes: The file.
    ///   - passphrase: The passphrase, once the user typed one.
    ///   - accountID: The account.
    ///   - dialog: The passphrase dialog it was asked for in, which closes
    ///     with it; closed before, it stops the import. `nil` for none.
    func importPgpKey(bytes: Data, passphrase: String?, for accountID: Int64, from dialog: UUID? = nil) async {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let service: MailService = self.service
        let result: PgpImport? = try? await Background.run { service.importPgpKey(bytes: bytes, passphrase: passphrase) }
        guard dialog == nil || encryption.importForm?.id == dialog else {
            return
        }
        guard let result else {
            notice = "Could not read the key"
            return
        }
        switch result {
        case .imported(let key):
            if dialog != nil {
                encryption.importForm = nil
            }
            await keep(key, for: account)
        case .notAKey:
            if dialog != nil {
                encryption.importForm = nil
            }
            notice = "Not a PGP secret key"
        case .needsPassphrase:
            encryption.importForm = PgpImportForm(accountID: accountID, bytes: bytes, passphrase: "")
        case .wrongPassphrase:
            notice = "Wrong passphrase"
        }
    }

    /// Keep a key for an account, hand it to the core, and bring what is shown in line.
    ///
    /// - Parameters:
    ///   - key: The key with its secret half.
    ///   - account: The account: the key is stored under its address and
    ///     handed to the core under its id.
    private func keep(_ key: NewPgpKey, for account: AccountInfo) async {
        let service: MailService = self.service
        let store: PgpKeyStore = self.pgpKeys
        let email: String = account.email
        let accountID: Int64 = account.id
        do {
            try await Background.run {
                try store.withKeysUnchanged {
                    try store.store(key.secret, for: email)
                    _ = service.setPgpSecretKey(accountID: accountID, secret: key.secret)
                }
            }
        } catch {
            notice = "Could not keep the key: \(ErrorText.describe(error))"
            return
        }
        await reloadEncryption()
        relistEncryptedMailInBackground()
        await readUnopenedMailAgain()
    }

    /// A row of the "Export…" menu: save the public key, or open the dialog
    /// that asks for a passphrase for the private one.
    ///
    /// - Parameters:
    ///   - half: Which half.
    ///   - accountID: The account.
    func exportPgpKey(_ half: PgpKeyHalf, of accountID: Int64) {
        switch half {
        case .publicKey:
            let panels: KeyPanels = encryption.panels
            Task { await exportPublicPgpKey(for: accountID, panels: panels) }
        case .privateKey:
            encryption.exportForm = PgpExportForm(accountID: accountID)
        }
    }

    /// Close the Export private key dialog (Cancel, Esc).
    public func cancelPgpExport() {
        encryption.exportForm = nil
    }

    /// Export of the Export private key dialog (Return when enabled): ask
    /// where to save and write the key, locked with the passphrase and
    /// readable by this user only. The dialog closes once the file is
    /// written; without a place to save it stays open. Cancel meanwhile
    /// writes nothing.
    public func submitPgpExport() async {
        guard let form = encryption.exportForm, form.canExport,
            let account = sidebar.accounts.first(where: { $0.id == form.accountID }),
            let url = await encryption.panels.chooseSaveLocation(EncryptionText.privateExportName(for: account.email)),
            encryption.exportForm == form
        else {
            return
        }
        let service: MailService = self.service
        let accountID: Int64 = form.accountID
        let passphrase: String = form.passphrase
        let isWritten: Bool? = try? await Background.run {
            guard let key = service.exportPgpSecretKey(accountID: accountID, passphrase: passphrase) else {
                return false
            }
            return FileManager.default.createFile(
                atPath: url.path(percentEncoded: false), contents: Data(key.utf8), attributes: [.posixPermissions: 0o600])
        }
        guard isWritten == true else {
            notice = "Could not save the key"
            return
        }
        if encryption.exportForm?.id == form.id {
            encryption.exportForm = nil
        }
    }

    /// "Public Key…" of the "Export…" menu: ask where to save and write the armored public key.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - panels: The file panels.
    public func exportPublicPgpKey(for accountID: Int64, panels: KeyPanels) async {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }),
            let key = encryption.keys[accountID],
            let url = await panels.chooseSaveLocation(EncryptionText.exportName(for: account.email))
        else {
            return
        }
        let text: String = key.publicArmored
        do {
            try await Background.run { try Data(text.utf8).write(to: url, options: [.atomic]) }
        } catch {
            notice = "Could not save the key: \(ErrorText.describe(error))"
        }
    }

    /// "Remove…": open the dialog that asks first.
    ///
    /// - Parameter accountID: The account.
    public func askToRemovePgpKey(for accountID: Int64) {
        encryption.removalCandidate = accountID
    }

    /// Close the Remove dialog without removing (Cancel, Esc).
    public func cancelPgpKeyRemoval() {
        encryption.removalCandidate = nil
    }

    /// Remove of the dialog: delete the account's key from the store and
    /// the core; mail encrypted to it is listed as unopened again.
    public func removePgpKey() async {
        guard let accountID = encryption.removalCandidate else {
            return
        }
        encryption.removalCandidate = nil
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let service: MailService = self.service
        let store: PgpKeyStore = self.pgpKeys
        let email: String = account.email
        do {
            try await Background.run {
                try store.withKeysUnchanged {
                    try store.remove(for: email)
                    _ = service.setPgpSecretKey(accountID: accountID, secret: nil)
                }
            }
        } catch {
            notice = "Could not remove the key: \(ErrorText.describe(error))"
            return
        }
        await reloadEncryption()
        relistEncryptedMailInBackground()
    }

    /// The "Search encrypted mail" checkbox: store the choice; the core
    /// lists and indexes encrypted mail by what is inside (on) or forgets
    /// what was inside (off), in the background.
    ///
    /// - Parameter on: The choice.
    public func setSearchEncryptedMail(_ on: Bool) {
        encryption.searchesEncryptedMail = on
        let service: MailService = self.service
        Task { [weak self] in
            do {
                let changed: UInt64 = try await Background.run { try service.setSearchEncryptedMail(on: on) }
                if changed > 0 {
                    await self?.refreshAfterChange()
                }
            } catch {
                self?.encryption.searchesEncryptedMail = !on
                self?.notice = "Could not change the setting: \(ErrorText.describe(error))"
            }
        }
    }

    /// "Add Key…" on a message that could not be opened: show Settings ›
    /// Accounts with the account of that address selected.
    ///
    /// - Parameter address: The account's address.
    public func openEncryptionSettings(for address: String) {
        settings.select(.accounts)
        if let account = sidebar.accounts.first(where: { SenderAddresses.same($0.email, address) }) {
            settings.selectAccount(account.id)
        }
        environment.openSettings()
    }
}

/// What the core holds about the user's keys, read in one go off the main thread.
struct EncryptionSnapshot: Sendable {
    /// The OpenPGP keys by account id.
    let keys: [Int64: PgpKeyInfo]
    /// The S/MIME certificates by account id.
    let certificates: [Int64: OwnSmimeCertificate]
    /// The search choice.
    let searchesEncryptedMail: Bool
    /// How each account that signs its outgoing mail does it, by account id.
    let signing: [Int64: OutgoingSigning]

    /// Read the core.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - accounts: The accounts.
    /// - Returns: What it holds for them.
    static func read(from service: MailService, accounts: [AccountInfo]) -> EncryptionSnapshot {
        var keys: [Int64: PgpKeyInfo] = [:]
        var certificates: [Int64: OwnSmimeCertificate] = [:]
        var signing: [Int64: OutgoingSigning] = [:]
        for account in accounts {
            keys[account.id] = service.pgpKeyInfo(accountID: account.id)
            certificates[account.id] = service.smimeCertificate(email: account.email)
            signing[account.id] = (try? service.signOutgoing(accountID: account.id)) ?? nil
        }
        return EncryptionSnapshot(
            keys: keys, certificates: certificates, searchesEncryptedMail: service.searchEncryptedMail(),
            signing: signing)
    }
}
