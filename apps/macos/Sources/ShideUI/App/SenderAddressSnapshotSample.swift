import Foundation
import ShideCore

/// Development snapshots only: the Figma sample accounts and addresses of
/// "Compose, From menu" (147:14621) and "Settings · Accounts, addresses"
/// (147:14859), shown in memory. Never used in normal runs.
@MainActor
enum SenderAddressSnapshotSample {
    /// An address.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - name: Its name.
    ///   - main: Whether it is the account's own.
    ///   - isDefault: Whether it is the default.
    /// - Returns: The address.
    private static func address(_ email: String, _ name: String, main: Bool = false, isDefault: Bool = false)
        -> SenderAddressInfo
    {
        SenderAddressInfo(email: email, displayName: name, isMain: main, isDefault: isDefault)
    }

    /// The Work account's addresses.
    static let workAddresses: [SenderAddressInfo] = [
        address("gleb@work.example", "Gleb Vodovozov", main: true, isDefault: true),
        address("billing@work.example", "Billing"),
        address("gleb.v@work.example", "Gleb V."),
    ]

    /// Open a compose window over the sample accounts (Personal, Work, Shide
    /// OSS in sidebar order; writing from Work) with the From menu open.
    ///
    /// - Parameter model: The window model.
    static func openFromMenu(in model: AppModel) {
        let real: [Int64] = model.sidebar.accounts.map(\.id)
        let personalID: Int64 = real.first ?? -1
        let workID: Int64 = real.dropFirst().first ?? -2
        /// A sample account.
        func account(_ id: Int64, _ email: String, _ name: String, _ addresses: [SenderAddressInfo]) -> AccountInfo {
            AccountInfo(
                id: id, email: email, username: email, displayName: name, signature: "", canSync: true, auth: .password,
                usesLabels: false, addresses: addresses)
        }
        let samples: [AccountInfo] = [
            account(
                personalID, "gleb@fastmail.example", "Personal",
                [address("gleb@fastmail.example", "Gleb Vodovozov", main: true, isDefault: true),
                 address("hello@vodovozov.example", "Gleb")]),
            account(workID, "gleb@work.example", "Work", workAddresses),
            account(-3, "shide@project.example", "Shide OSS", [address("shide@project.example", "Shide", main: true, isDefault: true)]),
        ]
        model.composeNew()
        guard let compose = model.compose.models.values.first else {
            return
        }
        compose.accounts = samples
        compose.draft.accountID = workID
        compose.draft.fromAddress = nil
        compose.openFromMenu()
        compose.moveFromMenu(1)
    }

    /// Show the Work addresses for the second account (else the first) and
    /// select it in Settings › Accounts; optionally open Add address.
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - dialog: Whether to open the Add address dialog with the frame's values.
    ///   - empty: With the dialog, whether to leave its fields as they open
    ///     (no address yet, so Add is disabled).
    static func showAddresses(in model: AppModel, dialog: Bool, empty: Bool = false) {
        let accounts: [AccountInfo] = model.sidebar.accounts
        guard let account = accounts.dropFirst().first ?? accounts.first else {
            return
        }
        // With the dialog, Billing is the address being added (so Add is enabled, as in the frame).
        let shown: [SenderAddressInfo] = dialog ? workAddresses.filter { $0.email != "billing@work.example" } : workAddresses
        model.sidebar.showAddressesForSnapshot(shown, accountID: account.id)
        model.settings.selectAccount(account.id)
        if dialog {
            model.beginAddAddress(for: account.id)
            if !empty {
                model.settings.addressForm?.setEmail("billing@work.example")
                model.settings.addressForm?.setName("Billing")
            }
        }
    }
}
