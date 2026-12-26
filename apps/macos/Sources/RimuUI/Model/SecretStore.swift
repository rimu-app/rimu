import Foundation

/// Finds and stores the secret of an account; the only place the app touches
/// secrets. The secret is what the account's `AuthMethod` needs: a password
/// (or app password), or for Google a refresh token. Both live in the same
/// Keychain item.
///
/// Reading: first the Keychain generic password with service `app.rimu.mail`
/// and the e-mail address as account; then the development file
/// `<dataDir>/dev-secrets/<email>` with trailing newlines trimmed. Writing:
/// only the Keychain. Secrets are never logged or shown.
public struct SecretStore: Sendable {
    /// Looks up a generic password: (service, account) to password, or `nil`
    /// when there is no such item; one that cannot be read is an error.
    public typealias KeychainLookup = @Sendable (_ service: String, _ account: String) throws -> String?
    /// Stores a generic password: (service, account, password), adding or updating the item.
    public typealias KeychainWriter = @Sendable (_ service: String, _ account: String, _ password: String) throws -> Void
    /// Deletes a generic password item: (service, account); deleting a missing item is not an error.
    public typealias KeychainRemover = @Sendable (_ service: String, _ account: String) throws -> Void

    /// The Keychain service name shared with the `rimu` CLI.
    public static let keychainService: String = "app.rimu.mail"
    /// The development secrets directory inside the data directory.
    public static let devSecretsDirectory: String = "dev-secrets"

    /// The data directory holding `dev-secrets`.
    private let dataDirectory: URL
    /// The Keychain lookup; injected so tests never touch the real Keychain.
    private let keychain: KeychainLookup
    /// The Keychain writer; injected for the same reason.
    private let writer: KeychainWriter
    /// The Keychain remover; injected for the same reason.
    private let remover: KeychainRemover

    /// The app's store, in the system Keychain.
    ///
    /// - Parameter dataDirectory: The Rimu data directory.
    /// - Returns: The store.
    public static func system(dataDirectory: URL) -> SecretStore {
        SecretStore(
            dataDirectory: dataDirectory, writer: SystemKeychain.setGenericPassword,
            remover: SystemKeychain.deleteGenericPassword, keychain: SystemKeychain.genericPasswordIfPresent)
    }

    /// Create a store. Each operation is named, so that none reaches the
    /// system Keychain because it was left out (`system(dataDirectory:)`).
    ///
    /// - Parameters:
    ///   - dataDirectory: The Rimu data directory.
    ///   - writer: The Keychain writer.
    ///   - remover: The Keychain remover.
    ///   - keychain: The Keychain lookup.
    public init(
        dataDirectory: URL, writer: @escaping KeychainWriter, remover: @escaping KeychainRemover,
        keychain: @escaping KeychainLookup
    ) {
        self.dataDirectory = dataDirectory
        self.writer = writer
        self.remover = remover
        self.keychain = keychain
    }

    /// Store an account's secret in the Keychain (adding or updating the
    /// item). Blocks; call off the main thread.
    ///
    /// - Parameters:
    ///   - secret: The password or refresh token.
    ///   - email: The account's e-mail address.
    /// - Throws: The Keychain's error; the secret is never part of it.
    public func store(_ secret: String, for email: String) throws {
        try writer(Self.keychainService, email, secret)
    }

    /// Store an account's secret in place of the one the Keychain has. One
    /// that is there but cannot be read could not be put back later, so it
    /// is left as it is. Blocks; call off the main thread.
    ///
    /// - Parameters:
    ///   - secret: The password or refresh token.
    ///   - email: The account's e-mail address.
    /// - Returns: What was there, for `restore(_:for:)`; `nil` when there was no such item.
    /// - Throws: The Keychain's error, with nothing changed; no secret is part of it.
    func replace(with secret: String, for email: String) throws -> String? {
        let previous: String?
        do {
            previous = try keychain(Self.keychainService, email)
        } catch let error as SystemKeychain.ReadError {
            throw error.asWriteError
        }
        try store(secret, for: email)
        return previous
    }

    /// Put back what `replace(with:for:)` returned. Blocks; call off the
    /// main thread.
    ///
    /// - Parameters:
    ///   - secret: The secret; `nil` deletes the item.
    ///   - email: The account's e-mail address.
    /// - Throws: The Keychain's error; the secret is never part of it.
    func restore(_ secret: String?, for email: String) throws {
        if let secret {
            try writer(Self.keychainService, email, secret)
        } else {
            try remover(Self.keychainService, email)
        }
    }

    /// Delete an account's secret from the Keychain (a removed account).
    /// Blocks; call off the main thread. The development file is left alone.
    ///
    /// - Parameter email: The account's e-mail address.
    /// - Throws: `RemovalError` when the item could not be deleted; a missing one is fine.
    public func remove(for email: String) throws {
        do {
            try remover(Self.keychainService, email)
        } catch {
            throw RemovalError(service: Self.keychainService, reason: Self.reason(of: error))
        }
    }

    /// A Keychain item of an account that could not be deleted.
    public struct RemovalError: LocalizedError, Equatable {
        /// Its service name.
        public let service: String
        /// What the Keychain said.
        public let reason: String

        /// The item's service name, as Keychain Access shows it, and the reason.
        public var errorDescription: String? {
            "\(service): \(reason)"
        }
    }

    /// What the Keychain said about an item it did not delete.
    ///
    /// - Parameter error: The remover's error.
    /// - Returns: The system's text for its status, else the error's description.
    private static func reason(of error: Error) -> String {
        (error as? SystemKeychain.WriteError)?.reason ?? error.localizedDescription
    }

    /// The secret for an account (password or refresh token). An item that
    /// cannot be read counts as none. May block on the Keychain; call off
    /// the main thread.
    ///
    /// - Parameter email: The account's e-mail address.
    /// - Returns: The secret, or `nil` when neither source has one.
    public func secret(for email: String) -> String? {
        if let stored = try? keychain(Self.keychainService, email), !stored.isEmpty {
            return stored
        }
        return devFileSecret(for: email)
    }

    /// Read the development secrets file for an account.
    ///
    /// - Parameter email: The account's e-mail address; names containing a
    ///   path separator or starting with a dot are refused.
    /// - Returns: The file's contents without trailing newlines, or `nil`.
    func devFileSecret(for email: String) -> String? {
        guard !email.isEmpty, !email.contains("/"), !email.hasPrefix(".") else {
            return nil
        }
        let file: URL = dataDirectory
            .appendingPathComponent(Self.devSecretsDirectory, isDirectory: true)
            .appendingPathComponent(email, isDirectory: false)
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else {
            return nil
        }
        var trimmed: Substring = Substring(contents)
        while let last = trimmed.last, last == "\n" || last == "\r" || last == "\r\n" {
            trimmed = trimmed.dropLast()
        }
        return trimmed.isEmpty ? nil : String(trimmed)
    }
}
