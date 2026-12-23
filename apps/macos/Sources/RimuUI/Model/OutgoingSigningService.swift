import Foundation
import RimuCore

/// What the UI asks of the mail core about signing outgoing mail: each
/// account's choice and whether a message from an address will be
/// signed. Every method may block; call them off the main
/// thread.
public protocol OutgoingSigningService: AnyObject, Sendable {
    /// How an account signs the mail it sends.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its choice; `nil` for off.
    /// - Throws: `RimuError` when the store fails.
    func signOutgoing(accountID: Int64) throws -> OutgoingSigning?

    /// Choose how an account signs the mail it sends.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signing: The way; `nil` for off.
    /// - Throws: `RimuError` when the store fails.
    func setSignOutgoing(accountID: Int64, signing: OutgoingSigning?) throws

    /// How a message from an address of an account will be signed.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - from: The chosen sending address; `nil` for the account's default.
    /// - Returns: The account's way when the address has a certificate or
    ///   key of that kind; `nil` when the message goes unsigned.
    /// - Throws: `RimuError` when the store fails, and when the address has
    ///   none but the certificates or keys were not read or reading them
    ///   failed: the answer is not known then, and such a message is not queued.
    func signsFrom(accountID: Int64, from: String?) throws -> OutgoingSigning?

    /// Hand the core every stored PGP key and which accounts' key stores
    /// were read, in one step; they replace the keys it holds.
    ///
    /// - Parameters:
    ///   - keys: Each account's stored key, for the accounts that have one.
    ///   - accountsRead: The ids of the accounts whose key store was
    ///     read (with or without a key in it); one whose store could not
    ///     be read is left out.
    /// - Returns: Whether the lookup is complete: every account there is
    ///   was read and the core took every stored key. An account added
    ///   later makes it incomplete until a call that names it.
    func setPgpSecretKeys(keys: [StoredPgpSecret], accountsRead: [Int64]) -> Bool

    /// Tell the core that this run has no S/MIME certificates and reads
    /// none from the Keychain (a run on another data directory).
    func useNoKeychainIdentities()

    /// Undo of Cancel: queue again a message that Cancel moved to Drafts,
    /// to be signed as it was before, whatever the account's setting and
    /// the keys say now.
    ///
    /// The core reads the saved draft itself, as it is saved at that
    /// moment, and queues that version only, so a text read earlier is
    /// never what goes out.
    ///
    /// - Parameters:
    ///   - savedDraftId: The saved draft, which is deleted in the same step.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: The outbox id.
    /// - Throws: `RimuError` when it cannot be queued (the draft is gone,
    ///   for one); then nothing changed.
    func sendCancelledAgain(savedDraftId: Int64, undoSeconds: UInt32) throws -> Int64
}

/// Signing outgoing mail: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.signOutgoing(accountId:)`.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its choice; `nil` for off.
    /// - Throws: `RimuError` when the store fails.
    public func signOutgoing(accountID: Int64) throws -> OutgoingSigning? {
        try core.signOutgoing(accountId: accountID)
    }

    /// Forwards to `Rimu.setSignOutgoing(accountId:signing:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signing: The way; `nil` for off.
    /// - Throws: `RimuError` when the store fails.
    public func setSignOutgoing(accountID: Int64, signing: OutgoingSigning?) throws {
        try core.setSignOutgoing(accountId: accountID, signing: signing)
    }

    /// Forwards to `Rimu.signsFrom(accountId:from:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - from: The chosen sending address; `nil` for the account's default.
    /// - Returns: How the message will be signed; `nil` for unsigned.
    /// - Throws: `RimuError` when the store fails.
    public func signsFrom(accountID: Int64, from: String?) throws -> OutgoingSigning? {
        try core.signsFrom(accountId: accountID, from: from)
    }

    /// Forwards to `Rimu.setPgpSecretKeys(keys:accountsRead:)`.
    ///
    /// - Parameters:
    ///   - keys: Each account's stored key.
    ///   - accountsRead: The accounts whose key store was read.
    /// - Returns: Whether the lookup is complete.
    public func setPgpSecretKeys(keys: [StoredPgpSecret], accountsRead: [Int64]) -> Bool {
        core.setPgpSecretKeys(keys: keys, accountsRead: accountsRead)
    }

    /// Forwards to `Rimu.useNoKeychainIdentities()`.
    public func useNoKeychainIdentities() {
        core.useNoKeychainIdentities()
    }

    /// Forwards to `Rimu.sendCancelledAgain(savedDraftId:undoSeconds:)`.
    ///
    /// - Parameters:
    ///   - savedDraftId: The saved draft.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: The outbox id.
    /// - Throws: `RimuError` when it cannot be queued.
    public func sendCancelledAgain(savedDraftId: Int64, undoSeconds: UInt32) throws -> Int64 {
        try core.sendCancelledAgain(savedDraftId: savedDraftId, undoSeconds: undoSeconds)
    }
}

/// The words of the "Sign outgoing mail" row (Figma "Settings · Accounts,
/// sign outgoing mail" and its menu) and of the signed mark.
public enum OutgoingSigningText {
    /// The row's label.
    public static let row: String = "Sign outgoing mail"

    /// What the mark next to From says to VoiceOver and as a tooltip, and
    /// what Zen's footer says.
    public static let signed: String = "Signed"

    /// The menu's choices, top first: off, then the two ways in the order of
    /// the Encryption list above the pop-up.
    public static let choices: [OutgoingSigning?] = [nil, .pgp, .smime]

    /// A choice's title.
    ///
    /// - Parameter signing: The way; `nil` for off.
    /// - Returns: "Off", "With PGP key" or "With S/MIME certificate".
    public static func title(of signing: OutgoingSigning?) -> String {
        switch signing {
        case nil: return "Off"
        case .pgp: return "With PGP key"
        case .smime: return "With S/MIME certificate"
        }
    }
}
