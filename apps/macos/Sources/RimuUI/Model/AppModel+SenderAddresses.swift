import Foundation
import RimuCore

/// The addresses accounts send from (Settings › Accounts › Addresses).
extension AppModel {
    /// Open the Add address dialog for an account, the name prefilled with the account's.
    ///
    /// - Parameter accountID: The account.
    public func beginAddAddress(for accountID: Int64) {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        settings.addressForm = AddAddressForm(
            accountID: accountID, accountName: AccountText.name(of: account), name: account.displayName)
    }

    /// Close the Add address dialog (Cancel, Esc).
    public func cancelAddAddress() {
        settings.addressForm = nil
    }

    /// Whether the dialog's Add is enabled.
    public var canAddAddress: Bool {
        guard let form = settings.addressForm,
            let account = sidebar.accounts.first(where: { $0.id == form.accountID })
        else {
            return false
        }
        return form.canAdd(existing: SenderAddresses.all(of: account))
    }

    /// Add the dialog's address (Add, Return when enabled) off the main
    /// thread, then reload the accounts and close the dialog. A failure keeps
    /// the dialog open and shows the notice.
    public func submitAddAddress() async {
        guard canAddAddress, let form = settings.addressForm else {
            return
        }
        let service: MailService = self.service
        let email: String = FormText.used(form.email)
        let name: String = FormText.used(form.name)
        do {
            _ = try await Background.run {
                try service.addSenderAddress(accountId: form.accountID, email: email, displayName: name)
            }
            settings.addressForm = nil
            await sidebar.load()
            refreshSendersOfOpenDrafts()
        } catch {
            notice = "Could not add the address: \(ErrorText.describe(error))"
        }
    }

    /// Make an address the account's default.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - accountID: The account.
    public func makeDefaultSender(_ email: String, account accountID: Int64) async {
        let service: MailService = self.service
        do {
            try await Background.run { try service.setDefaultSender(accountId: accountID, email: email) }
            await sidebar.load()
            refreshSendersOfOpenDrafts()
        } catch {
            notice = "Could not change the default address: \(ErrorText.describe(error))"
        }
    }

    /// Remove an alias at once and offer undo ("Removed <address>"); the
    /// account's own address cannot be removed.
    ///
    /// - Parameters:
    ///   - email: The alias.
    ///   - accountID: The account.
    public func removeSenderAddress(_ email: String, account accountID: Int64) async {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }),
            let address = SenderAddresses.all(of: account).first(where: { SenderAddresses.exact($0.email, email) }),
            !address.isMain
        else {
            return
        }
        let service: MailService = self.service
        do {
            _ = try await Background.run { try service.removeSenderAddress(accountId: accountID, email: email) }
            await sidebar.load()
            refreshSendersOfOpenDrafts()
            undo.present(
                UndoOffer(
                    kind: .senderAddress(
                        accountID: accountID, email: email, displayName: address.displayName, wasDefault: address.isDefault),
                    label: RemoteSenderText.removed(email), accountID: accountID))
        } catch {
            notice = "Could not remove the address: \(ErrorText.describe(error))"
        }
    }

    /// Undo a removal: add the address again with its name, and make it the
    /// default again when it was.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - displayName: Its name.
    ///   - wasDefault: Whether it was the default.
    ///   - accountID: The account.
    /// - Returns: Whether it was taken back; a notice says why not.
    func restoreSenderAddress(_ email: String, displayName: String, wasDefault: Bool, account accountID: Int64) async -> Bool {
        let service: MailService = self.service
        do {
            try await Background.run {
                _ = try service.addSenderAddress(accountId: accountID, email: email, displayName: displayName)
                if wasDefault {
                    try service.setDefaultSender(accountId: accountID, email: email)
                }
            }
            await sidebar.load()
            refreshSendersOfOpenDrafts()
            if let error = sidebar.loadError {
                notice = error
                return false
            }
            return true
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
            return false
        }
    }
}
