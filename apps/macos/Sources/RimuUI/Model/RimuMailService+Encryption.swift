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

    /// Forwards to `Rimu.setPgpSecretKey(email:secret:)`.
    ///
    /// - Parameters:
    ///   - email: The account's address.
    ///   - secret: The key, or `nil` to remove it.
    /// - Returns: Whether the core's keys changed.
    public func setPgpSecretKey(email: String, secret: Data?) -> Bool {
        core.setPgpSecretKey(email: email, secret: secret)
    }

    /// Forwards to `Rimu.pgpKeyInfo(email:)`.
    ///
    /// - Parameter email: The account's address.
    /// - Returns: What the key is, or `nil`.
    public func pgpKeyInfo(email: String) -> PgpKeyInfo? {
        core.pgpKeyInfo(email: email)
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
    /// - Returns: The stored choice.
    public func searchEncryptedMail() -> Bool {
        core.searchEncryptedMail()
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
}
