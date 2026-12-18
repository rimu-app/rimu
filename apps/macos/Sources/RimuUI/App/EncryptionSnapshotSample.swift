import Foundation
import RimuCore

/// Development aid for photographing encrypted mail (Figma "46 · Encrypted
/// mail"), in memory only: nothing is asked of the core and no key is
/// made or stored. `RIMU_SNAPSHOT_ENCRYPTION=` takes, for the open message
/// (open one first with `RIMU_SNAPSHOT_KEYS=j`),
///
/// - `pgp`, `smime`: the lock of a message that was opened, each also
///   with `-open` for its popover, and `pgp-signed` for the lock beside
///   the seal;
/// - `no-key`, `no-certificate`, `damaged`: the note of a message that
///   could not be opened;
///
/// and, for Settings › Accounts (with `RIMU_SNAPSHOT_SETTINGS=accounts`),
///
/// - `keys`: the selected account with a PGP key and an S/MIME certificate;
/// - `passphrase`: the Import PGP key dialog;
/// - `remove`: the Remove PGP key dialog over an account with a key.
@MainActor
enum EncryptionSnapshotSample {
    /// The frames' sender.
    private static let sender: String = "anna@petrova.studio"
    /// The frames' key id.
    private static let keyID: String = "9A3F62C17B0ED455"

    /// Show the state the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let value = environment["RIMU_SNAPSHOT_ENCRYPTION"] else {
            return
        }
        if applySettings(value, to: model) {
            return
        }
        guard let messageID = model.reader.state.row?.id else {
            return
        }
        let opens: Bool = value.hasSuffix("-open")
        let name: String = opens ? String(value.dropLast("-open".count)) : value
        let address: String = model.sidebar.accounts.first?.email ?? ""
        let status: EncryptionStatus
        switch name {
        case "pgp":
            status = .openedPgp(keyId: keyID)
        case "pgp-signed":
            status = .openedPgp(keyId: keyID)
            model.reader.showSigningSample(
                .pgpValid(signer: sender, keyId: "41C7D0B39E158F2A", keyFrom: .senderMail), for: messageID)
        case "smime":
            status = .openedSmime(issuer: "Sectigo")
        case "no-key":
            status = .noKey(kind: .pgp, address: address)
        case "no-certificate":
            status = .noKey(kind: .smime, address: address)
        case "damaged":
            status = .damaged
        default:
            // An unknown value: nothing is shown.
            return
        }
        model.reader.showEncryptionSample(status, for: messageID)
        if opens {
            model.reader.toggleEncryption(for: messageID)
        }
    }

    /// Show a state of Settings › Accounts.
    ///
    /// - Parameters:
    ///   - value: The environment's value.
    ///   - model: The window model.
    /// - Returns: Whether the value named a Settings state.
    private static func applySettings(_ value: String, to model: AppModel) -> Bool {
        guard let account = model.sidebar.accounts.first(where: { $0.id == model.settings.selectedAccountID })
            ?? model.sidebar.accounts.first
        else {
            return false
        }
        let key: PgpKeyInfo = PgpKeyInfo(keyId: keyID, fingerprint: "", emails: [account.email], publicArmored: "")
        switch value {
        case "keys":
            model.encryption.keys[account.email] = key
            // 3 Mar 2027, noon UTC.
            model.encryption.certificates[account.email] = OwnSmimeCertificate(issuer: "Sectigo", notAfter: 1_804_075_200)
        case "passphrase":
            model.encryption.importForm = PgpImportForm(accountID: account.id, bytes: Data(), passphrase: "correct horse")
        case "remove":
            model.encryption.keys[account.email] = key
            model.askToRemovePgpKey(for: account.id)
        default:
            // Not a Settings state.
            return false
        }
        return true
    }
}
