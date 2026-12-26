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
    /// thread, then reload the accounts and close the dialog, which does not
    /// change meanwhile. A failure keeps the dialog open and shows the notice.
    /// One opened after a Cancel is left alone.
    public func submitAddAddress() async {
        guard canAddAddress, let form = settings.addressForm, !form.isAdding else {
            return
        }
        settings.addressForm?.isAdding = true
        let service: MailService = self.service
        let email: String = FormText.used(form.email)
        let name: String = FormText.used(form.name)
        do {
            _ = try await Background.run {
                try service.addSenderAddress(accountId: form.accountID, email: email, displayName: name)
            }
            if settings.addressForm?.id == form.id {
                settings.addressForm = nil
            }
            await sidebar.load()
            refreshSendersOfOpenDrafts()
        } catch {
            if settings.addressForm?.id == form.id {
                settings.addressForm?.isAdding = false
            }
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

    /// Remove an alias at once and offer undo ("Removed <address>"), of what
    /// the store had, not of the row; the account's own address cannot be removed.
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
            let removed: SenderAddressInfo? = try await Background.run {
                try service.removeSenderAddress(accountId: accountID, email: email)
            }
            await sidebar.load()
            refreshSendersOfOpenDrafts()
            guard let removed else {
                // It was gone already.
                return
            }
            undo.present(
                UndoOffer(
                    kind: .senderAddress(accountID: accountID, removed: removed),
                    label: RemoteSenderText.removed(removed.email), accountID: accountID))
        } catch {
            notice = "Could not remove the address: \(ErrorText.describe(error))"
        }
    }

    /// Undo a removal: the address is back with its name, and the default
    /// again when it was, unless another one was made that since.
    ///
    /// - Parameters:
    ///   - removed: The address as it was stored.
    ///   - accountID: The account.
    /// - Returns: Whether it was taken back; a notice says why not.
    func restoreSenderAddress(_ removed: SenderAddressInfo, account accountID: Int64) async -> Bool {
        let service: MailService = self.service
        do {
            try await Background.run { try service.restoreSenderAddress(accountId: accountID, removed: removed) }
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
