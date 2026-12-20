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

    /// Tell the core how reading the stored PGP keys went, after the keys
    /// that were found are handed over.
    ///
    /// - Parameter complete: Whether every account's key store was read
    ///   (with or without a key in it); `false` when reading any failed.
    func setPgpKeysRead(complete: Bool)

    /// Tell the core that this run has no S/MIME certificates and reads
    /// none from the Keychain (a run on another data directory).
    func useNoKeychainIdentities()

    /// Undo of Cancel: queue again a message that Cancel moved to Drafts,
    /// to be signed as it was before, whatever the account's setting and
    /// the keys say now.
    ///
    /// - Parameters:
    ///   - draft: The draft as loaded.
    ///   - savedDraftId: Its saved draft, which is deleted in the same step.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: The outbox id.
    /// - Throws: `RimuError` when it cannot be queued; then nothing changed.
    func sendCancelledAgain(draft: DraftInfo, savedDraftId: Int64, undoSeconds: UInt32) throws -> Int64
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

    /// Forwards to `Rimu.setPgpKeysRead(complete:)`.
    ///
    /// - Parameter complete: Whether every account's key store was read.
    public func setPgpKeysRead(complete: Bool) {
        core.setPgpKeysRead(complete: complete)
    }

    /// Forwards to `Rimu.useNoKeychainIdentities()`.
    public func useNoKeychainIdentities() {
        core.useNoKeychainIdentities()
    }

    /// Forwards to `Rimu.sendCancelledAgain(draft:savedDraftId:undoSeconds:)`.
    ///
    /// - Parameters:
    ///   - draft: The draft as loaded.
    ///   - savedDraftId: Its saved draft.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: The outbox id.
    /// - Throws: `RimuError` when it cannot be queued.
    public func sendCancelledAgain(draft: DraftInfo, savedDraftId: Int64, undoSeconds: UInt32) throws -> Int64 {
        try core.sendCancelledAgain(draft: draft, savedDraftId: savedDraftId, undoSeconds: undoSeconds)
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

    /// The menu's choices, top first: off, then the two ways.
    public static let choices: [OutgoingSigning?] = [nil, .smime, .pgp]

    /// A choice's title.
    ///
    /// - Parameter signing: The way; `nil` for off.
    /// - Returns: "Off", "With S/MIME certificate" or "With PGP key".
    public static func title(of signing: OutgoingSigning?) -> String {
        switch signing {
        case nil: return "Off"
        case .smime: return "With S/MIME certificate"
        case .pgp: return "With PGP key"
        }
    }
}
