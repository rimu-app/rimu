import Foundation

/// Finds and stores the secret of an account; the only place the app touches
/// secrets. The secret is what the account's `AuthMethod` needs: a password
/// (or app password), or for Google a refresh token. Both live in the same
/// Keychain item.
///
/// Reading: first the Keychain generic password with service `app.rimu.mail`
/// and the e-mail address as account; then the same item under the services
/// the app used while it was called Kitte (`app.kitte.mail`) and Shide
/// (`app.shide.mail`), which is copied to the current service when found and
/// left in place; then the development file
/// `<dataDir>/dev-secrets/<email>` with trailing newlines trimmed. Writing:
/// only the Keychain. Secrets are never logged or shown.
public struct SecretStore: Sendable {
    /// Looks up a generic password: (service, account) to password, or `nil`.
    public typealias KeychainLookup = @Sendable (_ service: String, _ account: String) -> String?
    /// Stores a generic password: (service, account, password), adding or updating the item.
    public typealias KeychainWriter = @Sendable (_ service: String, _ account: String, _ password: String) throws -> Void
    /// Deletes a generic password item: (service, account); deleting a missing item is not an error.
    public typealias KeychainRemover = @Sendable (_ service: String, _ account: String) throws -> Void

    /// The Keychain service name shared with the `rimu` CLI.
    public static let keychainService: String = "app.rimu.mail"
    /// The service names from when the app was called Kitte and Shide,
    /// newest first. Read as a fallback, never written.
    public static let legacyKeychainServices: [String] = LegacyMigration.formerNames.map(\.bundleIdentifier)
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

    /// Create a store.
    ///
    /// - Parameters:
    ///   - dataDirectory: The Rimu data directory.
    ///   - writer: The Keychain writer; defaults to the system Keychain.
    ///   - remover: The Keychain remover; defaults to the system Keychain.
    ///   - keychain: The Keychain lookup; defaults to the system Keychain.
    public init(
        dataDirectory: URL,
        writer: @escaping KeychainWriter = SystemKeychain.setGenericPassword,
        remover: @escaping KeychainRemover = SystemKeychain.deleteGenericPassword,
        keychain: @escaping KeychainLookup = SystemKeychain.genericPassword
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

    /// What the Keychain has under the current service, looking nowhere else
    /// and copying nothing (see `secret(for:)`). Blocks; call off the main thread.
    ///
    /// - Parameter email: The account's e-mail address.
    /// - Returns: The secret, or `nil` when there is no such item.
    func currentSecret(for email: String) -> String? {
        keychain(Self.keychainService, email)
    }

    /// Put back what `currentSecret(for:)` returned before `store(_:for:)`.
    /// Items from before the renames were not touched and stay. Blocks; call
    /// off the main thread.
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

    /// Delete an account's secret from the Keychain (a removed account),
    /// under the current service and the ones from before the renames. Each
    /// is tried, whatever became of the others. Blocks; call off the main thread. The development file is left alone.
    ///
    /// - Parameter email: The account's e-mail address.
    /// - Throws: `RemovalError` with every item that could not be deleted; a missing one is fine.
    public func remove(for email: String) throws {
        var failures: [RemovalError.Failure] = []
        // Also the copies from before the renames, or the next lookup would bring one back.
        for service in [Self.keychainService] + Self.legacyKeychainServices {
            do {
                try remover(service, email)
            } catch {
                failures.append(RemovalError.Failure(service: service, reason: Self.reason(of: error)))
            }
        }
        if !failures.isEmpty {
            throw RemovalError(failures: failures)
        }
    }

    /// Keychain items of an account that could not be deleted.
    public struct RemovalError: LocalizedError, Equatable {
        /// One item.
        public struct Failure: Equatable, Sendable {
            /// Its service name.
            public let service: String
            /// What the Keychain said.
            public let reason: String
        }

        /// The items, the current service's first.
        public let failures: [Failure]

        /// A line per item: its service name, as Keychain Access shows it, and the reason.
        public var errorDescription: String? {
            failures.map { "\($0.service): \($0.reason)" }.joined(separator: "\n")
        }
    }

    /// What the Keychain said about an item it did not delete.
    ///
    /// - Parameter error: The remover's error.
    /// - Returns: The system's text for its status, else the error's description.
    private static func reason(of error: Error) -> String {
        (error as? SystemKeychain.WriteError)?.reason ?? error.localizedDescription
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
        for legacyService in Self.legacyKeychainServices {
            if let legacy = keychain(legacyService, email), !legacy.isEmpty {
                // Stored under a former name: keep a copy under the current
                // service, so the old item is asked for only once.
                try? writer(Self.keychainService, email, legacy)
                return legacy
            }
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
