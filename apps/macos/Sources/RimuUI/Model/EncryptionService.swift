import Foundation
import RimuCore

/// What the UI asks of the mail core about encrypted mail: the user's own
/// keys and certificates, and whether what is inside encrypted mail is
/// listed and searched. Every method may block; call them off the main thread.
public protocol EncryptionService: AnyObject, Sendable {
    /// Make a new OpenPGP key for an address. Nothing is stored.
    ///
    /// - Parameters:
    ///   - name: The owner's name.
    ///   - email: The address.
    /// - Returns: The key with its secret half, or `nil` when it could not be made.
    func generatePgpKey(name: String, email: String) -> NewPgpKey?

    /// Read an OpenPGP secret key from a file's bytes. Nothing is stored.
    ///
    /// - Parameters:
    ///   - bytes: The file, armored or binary.
    ///   - passphrase: The passphrase, when the key is locked.
    /// - Returns: The key, or why it could not be read.
    func importPgpKey(bytes: Data, passphrase: String?) -> PgpImport

    /// Check a sender's PGP signatures with a key from a file.
    ///
    /// - Parameters:
    ///   - bytes: The file: a public key, armored or binary.
    ///   - address: The sender's address, as `SigningStatus.noKey` has it.
    /// - Returns: What became of the file.
    /// - Throws: `RimuError` when the store fails.
    func addSenderPgpKey(bytes: Data, address: String) throws -> SenderKeyImport

    /// Give the core an account's secret key for this run, or take it away.
    ///
    /// - Parameters:
    ///   - accountID: The account. Keys belong to accounts by id, so two
    ///     accounts whose addresses differ only in case are kept apart.
    ///   - secret: The key as `NewPgpKey.secret` has it; `nil` removes it.
    /// - Returns: Whether the core's keys changed.
    func setPgpSecretKey(accountID: Int64, secret: Data?) -> Bool

    /// The key the core holds for an account.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: What the key is, or `nil` without one.
    func pgpKeyInfo(accountID: Int64) -> PgpKeyInfo?

    /// Read the S/MIME certificates with private keys from the Keychain.
    ///
    /// - Returns: How many were found.
    func loadKeychainIdentities() -> UInt32

    /// The S/MIME certificate the core would open an account's mail with.
    ///
    /// - Parameter email: The account's address.
    /// - Returns: The certificate, or `nil` when the Keychain has none for it.
    func smimeCertificate(email: String) -> OwnSmimeCertificate?

    /// Whether what is inside encrypted mail is listed and searched.
    ///
    /// - Returns: The choice the core follows; off until the user turns it on.
    func searchEncryptedMail() -> Bool

    /// The choice as the store has it. Turning the search off is followed a
    /// moment before it is stored, and only then no list shows what was inside.
    ///
    /// - Returns: The stored choice.
    /// - Throws: `RimuError` when it cannot be read.
    func storedSearchEncryptedMail() throws -> Bool

    /// Store the choice and bring the lists and the search index in line.
    ///
    /// - Parameter on: The choice.
    /// - Returns: How many messages are listed differently now.
    /// - Throws: `RimuError` when the store fails.
    func setSearchEncryptedMail(on: Bool) throws -> UInt64

    /// Bring the lists and the search index in line with the keys the core
    /// holds now (after a key was added or removed, and at launch).
    ///
    /// - Returns: How many messages are listed differently now.
    /// - Throws: `RimuError` when the store fails.
    func relistEncryptedMail() throws -> UInt64

    /// What a reply to or a forward of an encrypted message leaves out.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - kind: Whether it is replied to or forwarded.
    /// - Returns: The original, its files and the subjects with and without
    ///   its own; `nil` when the message is not encrypted or does not open.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func encryptedOriginal(messageId: UInt64, kind: AnswerKind) throws -> EncryptedOriginal?
}
