import Foundation

/// Finds and stores the secret of an account; the only place the app touches
/// secrets. The secret is what the account's `AuthMethod` needs: a password
/// (or app password), or for Google a refresh token. Both live in the same
/// Keychain item.
///
/// Reading: first the Keychain generic password with service `app.shide.mail`
/// and the e-mail address as account; then the development file
/// `<dataDir>/dev-secrets/<email>` with trailing newlines trimmed. Writing:
/// only the Keychain. Secrets are never logged or shown.
public struct SecretStore: Sendable {
    /// Looks up a generic password: (service, account) to password, or `nil`.
    public typealias KeychainLookup = @Sendable (_ service: String, _ account: String) -> String?
    /// Stores a generic password: (service, account, password), adding or updating the item.
    public typealias KeychainWriter = @Sendable (_ service: String, _ account: String, _ password: String) throws -> Void

    /// The Keychain service name shared with the `shide` CLI.
    public static let keychainService: String = "app.shide.mail"
    /// The development secrets directory inside the data directory.
    public static let devSecretsDirectory: String = "dev-secrets"

    /// The data directory holding `dev-secrets`.
    private let dataDirectory: URL
    /// The Keychain lookup; injected so tests never touch the real Keychain.
    private let keychain: KeychainLookup
    /// The Keychain writer; injected for the same reason.
    private let writer: KeychainWriter

    /// Create a store.
    ///
    /// - Parameters:
    ///   - dataDirectory: The Shide data directory.
    ///   - writer: The Keychain writer; defaults to the system Keychain.
    ///   - keychain: The Keychain lookup; defaults to the system Keychain.
    public init(
        dataDirectory: URL,
        writer: @escaping KeychainWriter = SystemKeychain.setGenericPassword,
        keychain: @escaping KeychainLookup = SystemKeychain.genericPassword
    ) {
        self.dataDirectory = dataDirectory
        self.writer = writer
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

    /// The secret for an account (password or refresh token). May block on
    /// the Keychain; call off the main thread.
    ///
    /// - Parameter email: The account's e-mail address.
    /// - Returns: The secret, or `nil` when neither source has one.
    public func secret(for email: String) -> String? {
        if let stored = keychain(Self.keychainService, email), !stored.isEmpty {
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
