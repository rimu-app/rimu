import Foundation
import RimuCore

/// Development aid for photographing signed mail (Figma "45 · Signed
/// mail") on the open message, in memory only: nothing is asked of the
/// core. `RIMU_SNAPSHOT_SIGNING=` takes
///
/// - `smime`, `pgp-own`: the green mark of a signature that holds;
/// - `pgp`: the neutral mark of one whose key only the sender's mail vouches
///   for;
/// - `invalid`, `other-address`, `untrusted`, `expired`: the red mark;
/// - `no-key`: the grey mark;
/// - `unreadable`, `weak-hash`, `future-date`, `expired-signature`,
///   `no-key-history`, `key-not-good`: the grey mark of a signature that
///   was not relied on for a reason of its own;
///
/// and any of them followed by `-open` (`smime-open`) with its popover
/// open. Open a message first (`RIMU_SNAPSHOT_KEYS=j`).
@MainActor
enum SigningSnapshotSample {
    /// The frames' sender.
    private static let sender: String = "anna@petrova.studio"

    /// Show the state the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let value = environment["RIMU_SNAPSHOT_SIGNING"], let messageID = model.reader.state.row?.id else {
            return
        }
        let opens: Bool = value.hasSuffix("-open")
        let name: String = opens ? String(value.dropLast("-open".count)) : value
        let status: SigningStatus
        switch name {
        case "smime":
            // 3 Mar 2027, noon UTC.
            status = .smimeValid(signer: sender, issuer: "Sectigo", validUntil: 1_804_075_200)
        case "pgp":
            status = .pgpValid(signer: sender, keyId: "41C7D0B39E158F2A", keyFrom: .senderMail)
        case "pgp-own":
            status = .pgpValid(signer: sender, keyId: "41C7D0B39E158F2A", keyFrom: .ownKey)
        case "invalid":
            status = .invalid
        case "other-address":
            status = .otherAddress(signer: "billing@petrova.example", from: sender)
        case "untrusted":
            status = .untrusted(issuer: "Petrova Studio CA")
        case "expired":
            // 3 Mar 2026, noon UTC.
            status = .expired(expired: 1_772_539_200)
        case "no-key":
            status = .noKey(from: sender)
        case "unreadable":
            status = .notChecked(reason: .unreadable)
        case "weak-hash":
            status = .notChecked(reason: .weakHash)
        case "future-date":
            status = .notChecked(reason: .futureDate)
        case "expired-signature":
            status = .notChecked(reason: .expired)
        case "no-key-history":
            status = .notChecked(reason: .noKeyHistory)
        case "key-not-good":
            status = .notChecked(reason: .keyNotGood)
        default:
            // An unknown value: no mark.
            return
        }
        model.reader.showSigningSample(status, for: messageID)
        if opens {
            model.reader.toggleSigning(for: messageID)
        }
    }
}
