import Foundation

/// Keeps the accounts' OpenPGP secret keys between runs; the only place the
/// app stores them. A key is kept unlocked, as the core hands it out
/// (`NewPgpKey.secret`), and is given back to the core at launch.
///
/// The packaged app on its own data keeps each key in the Keychain: a
/// generic password with service `app.rimu.mail.pgp` and the account's
/// address as account, the bytes in Base64. A run on another data directory
/// (development, snapshots, tests) leaves the Keychain alone and keeps the
/// keys as files `<dataDir>/dev-secrets/<email>.pgp`, readable by the user
/// only. Keys are never logged or shown.
public struct PgpKeyStore: Sendable {
    /// The Keychain service of the keys.
    public static let keychainService: String = "app.rimu.mail.pgp"
    /// The extension of a key file in `dev-secrets`.
    public static let fileExtension: String = "pgp"

    /// A stored key that is there and is not a key (not Base64).
    public struct UnreadableKey: Error, Equatable {}

    /// Reads the key of an address; `nil` when there is none, an error when it could not be read.
    private let reader: @Sendable (_ email: String) throws -> Data?
    /// Stores the key of an address, replacing one that is there.
    private let writer: @Sendable (_ email: String, _ key: Data) throws -> Void
    /// Deletes the key of an address; a missing key is not an error.
    private let remover: @Sendable (_ email: String) throws -> Void
    /// Whether this run reads the user's S/MIME certificates from the
    /// Keychain (`EncryptionService.loadKeychainIdentities`).
    public let readsKeychainCertificates: Bool
    /// Held while the keys are read and handed to the core as a batch,
    /// and while one key is changed here and in the core; shared by every
    /// copy of the store.
    private let changes: NSLock = NSLock()

    /// Create a store.
    ///
    /// - Parameters:
    ///   - readsKeychainCertificates: Whether the run reads S/MIME certificates from the Keychain.
    ///   - reader: Reads a key.
    ///   - writer: Stores a key.
    ///   - remover: Deletes a key.
    public init(
        readsKeychainCertificates: Bool,
        reader: @escaping @Sendable (_ email: String) throws -> Data?,
        writer: @escaping @Sendable (_ email: String, _ key: Data) throws -> Void,
        remover: @escaping @Sendable (_ email: String) throws -> Void
    ) {
        self.readsKeychainCertificates = readsKeychainCertificates
        self.reader = reader
        self.writer = writer
        self.remover = remover
    }

    /// Run work that reads or changes the stored keys and tells the core,
    /// with no other such work in between. Reading every account's key
    /// and publishing the batch takes a while; an import or a removal
    /// that ran in the middle would be overwritten by the batch, which
    /// was read before it, and the core would hold the old key (or none)
    /// as the complete answer. With this, each of the three runs whole,
    /// one after another. May block; call off the main thread, and do not
    /// call it from inside itself.
    ///
    /// - Parameter work: The reads or the change, with the call to the core.
    /// - Returns: What `work` returned.
    /// - Throws: What `work` threw.
    public func withKeysUnchanged<T>(_ work: () throws -> T) rethrows -> T {
        changes.lock()
        defer { changes.unlock() }
        return try work()
    }

    /// The key of an account. May block; call off the main thread.
    ///
    /// - Parameter email: The account's address.
    /// - Returns: The key, or `nil` when the account has none.
    /// - Throws: The store's error when a key may be there and could not be
    ///   read (the Keychain refused, a file is unreadable): not the same as
    ///   having none, since mail that should be signed must not go unsigned for it.
    public func key(for email: String) throws -> Data? {
        try reader(email)
    }

    /// Store an account's key, replacing one that is there. May block.
    ///
    /// - Parameters:
    ///   - key: The key, unlocked.
    ///   - email: The account's address.
    /// - Throws: The store's error; the key is never part of it.
    public func store(_ key: Data, for email: String) throws {
        try writer(email, key)
    }

    /// Delete an account's key. May block.
    ///
    /// - Parameter email: The account's address.
    /// - Throws: The store's error; a missing key is not one.
    public func remove(for email: String) throws {
        try remover(email)
    }

    /// The store of the app: the Keychain for the packaged app on its own
    /// data, files in the data directory for any other run.
    ///
    /// - Parameters:
    ///   - dataDirectory: The Rimu data directory.
    ///   - environment: The process environment.
    /// - Returns: The store.
    public static func live(dataDirectory: URL, environment: [String: String]) -> PgpKeyStore {
        DataDirectory.override(in: environment) == nil ? keychain() : files(dataDirectory: dataDirectory)
    }

    /// A store in the system Keychain, which also reads the user's S/MIME certificates.
    ///
    /// - Returns: The store.
    public static func keychain() -> PgpKeyStore {
        PgpKeyStore(
            readsKeychainCertificates: true,
            reader: { email in
                guard let stored = try SystemKeychain.genericPasswordIfPresent(service: keychainService, account: email)
                else {
                    return nil
                }
                guard let key = Data(base64Encoded: stored) else {
                    throw UnreadableKey()
                }
                return key
            },
            writer: { email, key in
                try SystemKeychain.setGenericPassword(
                    service: keychainService, account: email, password: key.base64EncodedString())
            },
            remover: { email in
                try SystemKeychain.deleteGenericPassword(service: keychainService, account: email)
            })
    }

    /// A store of files in a data directory's `dev-secrets`; the Keychain is never touched.
    ///
    /// - Parameter dataDirectory: The data directory.
    /// - Returns: The store.
    public static func files(dataDirectory: URL) -> PgpKeyStore {
        let folder: URL = dataDirectory.appendingPathComponent(SecretStore.devSecretsDirectory, isDirectory: true)
        return PgpKeyStore(
            readsKeychainCertificates: false,
            reader: { email in
                guard let file = file(for: email, in: folder), FileManager.default.fileExists(atPath: file.path) else {
                    return nil
                }
                return try Data(contentsOf: file)
            },
            writer: { email, key in
                guard let file = file(for: email, in: folder) else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try key.write(to: file, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            },
            remover: { email in
                guard let file = file(for: email, in: folder), FileManager.default.fileExists(atPath: file.path) else {
                    return
                }
                try FileManager.default.removeItem(at: file)
            })
    }

    /// A store that keeps nothing and reads no certificates (tests, previews).
    ///
    /// - Returns: The store.
    public static func none() -> PgpKeyStore {
        PgpKeyStore(readsKeychainCertificates: false, reader: { _ in nil }, writer: { _, _ in }, remover: { _ in })
    }

    /// The key file of an address.
    ///
    /// - Parameters:
    ///   - email: The address; one with a path separator or a leading dot is refused.
    ///   - folder: The `dev-secrets` folder.
    /// - Returns: The file, or `nil` for a refused address.
    private static func file(for email: String, in folder: URL) -> URL? {
        guard !email.isEmpty, !email.contains("/"), !email.hasPrefix(".") else {
            return nil
        }
        return folder.appendingPathComponent("\(email).\(fileExtension)", isDirectory: false)
    }
}
