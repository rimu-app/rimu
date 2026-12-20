import CryptoKit
import Foundation

/// Keeps the accounts' OpenPGP secret keys between runs; the only place the
/// app stores them. A key is kept unlocked, as the core hands it out
/// (`NewPgpKey.secret`), and is given back to the core at launch.
///
/// The packaged app on its own data keeps each key in the Keychain: a
/// generic password with service `app.rimu.mail.pgp` and the account's
/// address as account, the bytes in Base64. A run on another data directory
/// (development, snapshots, tests) leaves the Keychain alone and keeps the
/// keys as files in `<dataDir>/dev-secrets`, readable by the user only:
/// `<email>.pgp` for an address in lower-case ASCII, and
/// `key-<SHA-256 of the address>.pgp` for any other, so that two accounts
/// whose addresses differ only in case, or in how an accented letter is
/// composed, never share a file on a volume that ignores those
/// differences (`KeyFiles`). Keys are never logged or shown.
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
        let files: KeyFiles = KeyFiles(
            folder: dataDirectory.appendingPathComponent(SecretStore.devSecretsDirectory, isDirectory: true))
        return PgpKeyStore(
            readsKeychainCertificates: false,
            reader: { email in
                guard let file = files.existing(for: email) else {
                    return nil
                }
                return try Data(contentsOf: file)
            },
            writer: { email, key in
                guard let file = files.target(for: email) else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
                try key.write(to: file, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            },
            remover: { email in
                for file in files.all(for: email) {
                    try FileManager.default.removeItem(at: file)
                }
            })
    }

    /// A store that keeps nothing and reads no certificates (tests, previews).
    ///
    /// - Returns: The store.
    public static func none() -> PgpKeyStore {
        PgpKeyStore(readsKeychainCertificates: false, reader: { _ in nil }, writer: { _, _ in }, remover: { _ in })
    }
}

/// Where the file store keeps the key of each address, so that no two
/// addresses share a file.
///
/// A development volume usually ignores case and how an accented letter
/// is composed: `Rémi@x.pgp` and `rémi@x.pgp` are one file there. So only
/// an address in lower-case ASCII is kept under its own name,
/// `<email>.pgp`; any other is kept as `key-<SHA-256 of its UTF-8
/// bytes>.pgp`. Files written before this rule all have the form
/// `<email>.pgp`: such a file belongs to the address whose letters its
/// name has, case and all, and is read for that address alone, so a key
/// that two accounts used to share stays with the one that wrote it and
/// is never overwritten or deleted for the other.
struct KeyFiles: Sendable {
    /// The `dev-secrets` folder.
    let folder: URL

    /// The file an address's key is in now.
    ///
    /// - Parameter email: The address.
    /// - Returns: The file under the hashed name if there is one, else
    ///   the file named after the address when its name has the
    ///   address's very letters; `nil` when the address has no key file.
    func existing(for email: String) -> URL? {
        all(for: email).first
    }

    /// Every file that holds a key of an address: what removing its key deletes.
    ///
    /// - Parameter email: The address.
    /// - Returns: The hashed file and the file named after the address,
    ///   each only if it exists and is this address's.
    func all(for email: String) -> [URL] {
        guard Self.isUsable(email) else {
            return []
        }
        var found: [URL] = []
        let hashed: URL = hashedFile(for: email)
        if FileManager.default.fileExists(atPath: hashed.path) {
            found.append(hashed)
        }
        if nameOnDisk(for: email) == .own {
            found.append(namedFile(for: email))
        }
        return found
    }

    /// The file to write an address's key to.
    ///
    /// - Parameter email: The address.
    /// - Returns: The file named after the address when that name is safe
    ///   (lower-case ASCII) and no other address's file has it; else the
    ///   hashed file, unless the address already has a file, which is
    ///   then replaced. `nil` for an address that cannot name a file.
    func target(for email: String) -> URL? {
        guard Self.isUsable(email) else {
            return nil
        }
        if let existing = existing(for: email) {
            return existing
        }
        let plain: Bool = email.utf8.allSatisfy { $0 < 0x80 } && email == email.lowercased()
        return plain && nameOnDisk(for: email) == .free ? namedFile(for: email) : hashedFile(for: email)
    }

    /// What the folder holds under an address's own name.
    private enum NameOnDisk {
        /// Nothing: the name is free.
        case free
        /// A file with the address's very letters: this address's key.
        case own
        /// A file whose name differs in case: another address's key.
        case others
    }

    /// Look for a file named after an address.
    ///
    /// - Parameter email: The address.
    /// - Returns: Whether the name is free, this address's, or taken by
    ///   an address that differs in case. The volume gives names back
    ///   with accented letters decomposed, so both sides are compared
    ///   decomposed; case is compared exactly.
    private func nameOnDisk(for email: String) -> NameOnDisk {
        let wanted: String = "\(email).\(PgpKeyStore.fileExtension)"
        let exact: [UInt8] = Array(wanted.decomposedStringWithCanonicalMapping.utf8)
        let folded: String = wanted.decomposedStringWithCanonicalMapping.lowercased()
        let names: [String] = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var taken: Bool = false
        for name in names {
            let decomposed: String = name.decomposedStringWithCanonicalMapping
            if Array(decomposed.utf8) == exact {
                return .own
            }
            if Array(decomposed.lowercased().utf8) == Array(folded.utf8) {
                taken = true
            }
        }
        return taken ? .others : .free
    }

    /// The file named after an address, `<email>.pgp`.
    ///
    /// - Parameter email: The address.
    /// - Returns: The file.
    private func namedFile(for email: String) -> URL {
        folder.appendingPathComponent("\(email).\(PgpKeyStore.fileExtension)", isDirectory: false)
    }

    /// The file under the hash of an address, `key-<SHA-256>.pgp`.
    ///
    /// - Parameter email: The address; its UTF-8 bytes are hashed, so two
    ///   addresses that differ in any byte have two files.
    /// - Returns: The file.
    private func hashedFile(for email: String) -> URL {
        let digest: String = SHA256.hash(data: Data(email.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("key-\(digest).\(PgpKeyStore.fileExtension)", isDirectory: false)
    }

    /// Whether an address can name a file.
    ///
    /// - Parameter email: The address.
    /// - Returns: `false` for an empty one, one with a path separator, or a leading dot.
    private static func isUsable(_ email: String) -> Bool {
        !email.isEmpty && !email.contains("/") && !email.hasPrefix(".")
    }
}
