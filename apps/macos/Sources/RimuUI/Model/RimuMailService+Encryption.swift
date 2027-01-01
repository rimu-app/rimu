import Foundation
import RimuCore

/// Encrypted mail: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.generatePgpKey(name:email:)`.
    ///
    /// - Parameters:
    ///   - name: The owner's name.
    ///   - email: The address.
    /// - Returns: The key, or `nil`.
    public func generatePgpKey(name: String, email: String) -> NewPgpKey? {
        core.generatePgpKey(name: name, email: email)
    }

    /// Forwards to `Rimu.importPgpKey(bytes:passphrase:)`.
    ///
    /// - Parameters:
    ///   - bytes: The key file.
    ///   - passphrase: Its passphrase, if any.
    /// - Returns: The key, or why it could not be read.
    public func importPgpKey(bytes: Data, passphrase: String?) -> PgpImport {
        core.importPgpKey(bytes: bytes, passphrase: passphrase)
    }

    /// Forwards to `Rimu.setPgpSecretKey(accountId:secret:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - secret: The key, or `nil` to remove it.
    /// - Returns: Whether the core's keys changed.
    public func setPgpSecretKey(accountID: Int64, secret: Data?) -> Bool {
        core.setPgpSecretKey(accountId: accountID, secret: secret)
    }

    /// Forwards to `Rimu.pgpKeyInfo(accountId:)`.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: What the key is, or `nil`.
    public func pgpKeyInfo(accountID: Int64) -> PgpKeyInfo? {
        core.pgpKeyInfo(accountId: accountID)
    }

    /// Forwards to `Rimu.addSenderPgpKey(bytes:address:)`.
    ///
    /// - Parameters:
    ///   - bytes: The key file.
    ///   - address: The sender's address.
    /// - Returns: What became of the file.
    public func addSenderPgpKey(bytes: Data, address: String) throws -> SenderKeyImport {
        try core.addSenderPgpKey(bytes: bytes, address: address)
    }

    /// Forwards to `Rimu.loadKeychainIdentities()`.
    ///
    /// - Returns: How many certificates with keys were found.
    public func loadKeychainIdentities() -> UInt32 {
        core.loadKeychainIdentities()
    }

    /// Forwards to `Rimu.smimeCertificate(email:)`.
    ///
    /// - Parameter email: The account's address.
    /// - Returns: The certificate, or `nil`.
    public func smimeCertificate(email: String) -> OwnSmimeCertificate? {
        core.smimeCertificate(email: email)
    }

    /// Forwards to `Rimu.searchEncryptedMail()`.
    ///
    /// - Returns: The choice the core follows.
    public func searchEncryptedMail() -> Bool {
        core.searchEncryptedMail()
    }

    /// Forwards to `Rimu.storedSearchEncryptedMail()`.
    ///
    /// - Returns: The stored choice.
    public func storedSearchEncryptedMail() throws -> Bool {
        try core.storedSearchEncryptedMail()
    }

    /// Forwards to `Rimu.setSearchEncryptedMail(on:)`.
    ///
    /// - Parameter on: The choice.
    /// - Returns: How many messages are listed differently now.
    public func setSearchEncryptedMail(on: Bool) throws -> UInt64 {
        try core.setSearchEncryptedMail(on: on)
    }

    /// Forwards to `Rimu.relistEncryptedMail()`.
    ///
    /// - Returns: How many messages are listed differently now.
    public func relistEncryptedMail() throws -> UInt64 {
        try core.relistEncryptedMail()
    }

    /// Forwards to `Rimu.encryptedOriginal(messageId:kind:)`.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - kind: Whether it is replied to or forwarded.
    /// - Returns: What the answer leaves out, or `nil`.
    public func encryptedOriginal(messageId: UInt64, kind: AnswerKind) throws -> EncryptedOriginal? {
        try core.encryptedOriginal(messageId: messageId, kind: kind)
    }
}
