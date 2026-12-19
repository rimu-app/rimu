import Foundation
import RimuCore

/// Development aid for photographing signing outgoing mail (Figma "48 ·
/// Signing outgoing mail"), in memory only: nothing is stored and nothing
/// is signed. `RIMU_SNAPSHOT_SIGN_OUTGOING=` takes
///
/// - `settings`: the selected account signs with its S/MIME certificate
///   (with `RIMU_SNAPSHOT_SETTINGS=accounts` and
///   `RIMU_SNAPSHOT_ENCRYPTION=keys`); `settings-menu` also opens the
///   "Sign outgoing mail" menu;
/// - `compose`: a compose window whose draft will be signed; `zen` the
///   same in Zen;
/// - `quick`: the open quick reply will be signed (with
///   `RIMU_SNAPSHOT_QUICK_REPLY=`).
///
/// The Outbox message that could not be signed is
/// `RIMU_SNAPSHOT_OUTBOX=unsigned` (see `OutboxSnapshotSample`).
@MainActor
enum OutgoingSigningSnapshotSample {
    /// Show the state the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let value = environment["RIMU_SNAPSHOT_SIGN_OUTGOING"] else {
            return
        }
        switch value {
        case "settings", "settings-menu":
            guard let account = model.settings.selectedAccountID ?? model.sidebar.accounts.first?.id else {
                return
            }
            model.encryption.signing[account] = .smime
            if value == "settings-menu" {
                model.toggleGeneralMenu(.signOutgoing(accountID: account))
            }
        case "compose", "zen":
            FormattingSnapshotSample.openCompose(in: model)
            guard let compose = model.compose.models.values.first else {
                return
            }
            await compose.signingTask?.value
            compose.signing = .smime
            if value == "zen" {
                compose.toggleZen()
            }
            try? await Task.sleep(for: .seconds(1))
        case "quick":
            guard let compose = model.reader.quickReply?.compose else {
                return
            }
            await compose.signingTask?.value
            compose.signing = .smime
        default:
            // An unknown value: nothing is shown.
            return
        }
    }
}
