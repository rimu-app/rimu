import Foundation
import RimuCore

/// What the UI asks of the mail core about encrypting outgoing mail. Every
/// method may block; call them off the main thread.
public protocol OutgoingEncryptionService: AnyObject, Sendable {
    /// Whether a message can go encrypted, and to which keys.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - from: The chosen sending address; `nil` for the account's default.
    ///   - to: The addresses in To and Cc.
    /// - Returns: What is known of everyone's keys; `nil` when the sending
    ///   address has no key or certificate of its own, so there is no lock.
    /// - Throws: `RimuError` when the store fails.
    func checkEncryption(accountID: Int64, from: String?, to: [String]) throws -> EncryptionCheck?

    /// An account's PGP key with its secret half, locked with a passphrase.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - passphrase: The passphrase; not empty.
    /// - Returns: The armored key; `nil` when the account has none or it cannot be locked.
    func exportPgpSecretKey(accountID: Int64, passphrase: String) -> String?
}

/// Encrypting outgoing mail: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.checkEncryption(accountId:from:to:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - from: The chosen sending address; `nil` for the account's default.
    ///   - to: The addresses in To and Cc.
    /// - Returns: What is known of everyone's keys; `nil` for no lock.
    /// - Throws: `RimuError` when the store fails.
    public func checkEncryption(accountID: Int64, from: String?, to: [String]) throws -> EncryptionCheck? {
        try core.checkEncryption(accountId: accountID, from: from, to: to)
    }

    /// Forwards to `Rimu.exportPgpSecretKey(accountId:passphrase:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - passphrase: The passphrase.
    /// - Returns: The armored key, or `nil`.
    public func exportPgpSecretKey(accountID: Int64, passphrase: String) -> String? {
        core.exportPgpSecretKey(accountId: accountID, passphrase: passphrase)
    }
}

/// The words about encrypting outgoing mail (Figma "71 · Sending encrypted mail").
public enum OutgoingEncryptionText {
    /// What the closed lock and Zen's footer say.
    public static let encrypted: String = "Encrypted"
    /// What the open lock says to VoiceOver and as a tooltip.
    public static let encrypt: String = "Encrypt"
    /// The link that adds a person's key from a file.
    public static let addKey: String = "Add key…"
    /// The link that opens the lock.
    public static let dontEncrypt: String = "Don’t encrypt"
    /// The line of a message with a hidden recipient.
    public static let bcc: String = "Encrypted mail can’t have Bcc."

    /// The line about a person whose key is another one than before.
    ///
    /// - Parameter name: The person.
    /// - Returns: "Anna Petrova has a new key."
    public static func newKey(of name: String) -> String {
        "\(name) has a new key."
    }

    /// The popover's title.
    ///
    /// - Parameter kind: How the message is encrypted.
    /// - Returns: "ENCRYPTED · PGP" or "ENCRYPTED · S/MIME".
    public static func title(_ kind: EncryptionKind) -> String {
        switch kind {
        case .pgp: return "ENCRYPTED · PGP"
        case .smime: return "ENCRYPTED · S/MIME"
        }
    }
}
