import Foundation
import RimuCore

/// Development aid for photographing encrypted outgoing mail (Figma "71 ·
/// Sending encrypted mail"), in memory only: the core is not asked, nothing
/// is stored, encrypted or sent. `RIMU_SNAPSHOT_ENCRYPT_OUTGOING=` takes
///
/// - `open`, `closed`, `no-key`, `held`, `bcc`, `new-key`: a compose window
///   with the lock open, closed, blocked by a person without a key (`held`
///   after a Send, with the red line's background), by a Bcc, or closed over
///   a changed key; `keys` is `closed` with the popover open;
/// - `zen`: the encrypted draft in Zen;
/// - `quick`: the open quick reply blocked by a person without a key (with
///   `RIMU_SNAPSHOT_QUICK_REPLY=`), `quick-closed` encrypted;
/// - `export-menu`, `export-dialog`: Settings › Accounts with the "Export…"
///   menu or the Export private key dialog open (with
///   `RIMU_SNAPSHOT_SETTINGS=accounts` and `RIMU_SNAPSHOT_ENCRYPTION=keys`).
///
/// The Outbox message that could not be encrypted is
/// `RIMU_SNAPSHOT_OUTBOX=unencrypted` (see `OutboxSnapshotSample`).
@MainActor
enum OutgoingEncryptionSnapshotSample {
    /// Whether the lock's popover is open without the pointer; tests set it too.
    static var showsKeys: Bool = false

    /// The frames' people: Anna and Olga have keys, Tomás has none.
    private static let anna: String = "Anna Petrova <anna@petrova.studio>, "
    private static let olga: String = "Olga Lind <olga@lind.example>, "
    private static let tomas: String = "Tomás Ruiz <t.ruiz@old-domain.example>, "

    /// Show the state the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let value = environment["RIMU_SNAPSHOT_ENCRYPT_OUTGOING"] else {
            return
        }
        switch value {
        case "export-menu", "export-dialog":
            guard let account = model.settings.selectedAccountID ?? model.sidebar.accounts.first?.id else {
                return
            }
            if value == "export-menu" {
                model.toggleGeneralMenu(.exportPgpKey(accountID: account))
            } else {
                var form: PgpExportForm = PgpExportForm(accountID: account)
                form.passphrase = "correct horse"
                form.repeated = "correct"
                model.encryption.exportForm = form
            }
        case "quick", "quick-closed":
            guard let compose = model.reader.quickReply?.compose else {
                return
            }
            await show(to: anna + (value == "quick" ? tomas : ""), in: compose)
        case "open", "closed", "keys", "no-key", "held", "bcc", "new-key", "zen":
            FormattingSnapshotSample.openCompose(in: model)
            guard let compose = model.compose.models.values.first else {
                return
            }
            showsKeys = value == "keys"
            await show(
                to: anna + (value == "no-key" || value == "held" ? tomas : olga), bcc: value == "bcc" ? tomas : "",
                encrypts: value != "open", annaChanged: value == "new-key", in: compose)
            if value == "held" {
                compose.encryption.reducesMotion = { true }
                compose.encryption.hold(compose.encryptionLine?.text ?? "")
            }
            if value == "zen" {
                compose.toggleZen()
            }
            try? await Task.sleep(for: .seconds(1))
        default:
            // An unknown value: nothing is shown.
            return
        }
    }

    /// Give a draft its people and what the core would say of their keys.
    ///
    /// - Parameters:
    ///   - to: The To field.
    ///   - bcc: The Bcc field.
    ///   - encrypts: Whether the lock is closed.
    ///   - annaChanged: Whether Anna's key is another one than before.
    ///   - compose: The draft.
    private static func show(
        to: String, bcc: String = "", encrypts: Bool = true, annaChanged: Bool = false, in compose: ComposeModel
    ) async {
        compose.remember(Person(name: "Anna Petrova", email: "anna@petrova.studio"))
        compose.remember(Person(name: "Olga Lind", email: "olga@lind.example"))
        compose.remember(Person(name: "Tomás Ruiz", email: "t.ruiz@old-domain.example"))
        compose.draft.to = to
        compose.draft.bcc = bcc
        compose.draft.encrypts = encrypts
        await compose.encryption.task?.value
        // 12 November, 3 December and 28 December 2026, noon UTC.
        compose.encryption.check = EncryptionCheck(
            kind: .pgp, ownProblem: nil,
            recipients: [
                RecipientCheck(
                    address: "anna@petrova.studio",
                    key: .pgp(
                        fingerprint: "7D21C04B8E6FA3529B1D41C7D0B39E158F2A6C44", origin: .senderMail,
                        since: annaChanged ? 1_798_459_200 : 1_794_484_800, isNew: annaChanged)),
                RecipientCheck(
                    address: "olga@lind.example",
                    key: .pgp(
                        fingerprint: "C35A19F27740E8BD6215AF0393D86B1E47C2580D", origin: .file, since: 1_796_299_200,
                        isNew: false)),
                RecipientCheck(address: "t.ruiz@old-domain.example", key: .missing(problem: .noKey)),
            ])
    }
}
