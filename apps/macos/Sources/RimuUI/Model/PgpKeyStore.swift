import CryptoKit
import Foundation
import RimuCore

/// Keeps the accounts' OpenPGP secret keys between runs; the only place the
/// app stores them. A key is kept unlocked, as the core hands it out
/// (`NewPgpKey.secret`), and is given back to the core at launch.
///
/// The packaged app on its own data keeps each key in the Keychain: a
/// generic password with service `app.rimu.mail.pgp` and the account's
/// address as account, the bytes in Base64. A run on another data directory
/// (development, snapshots, tests) leaves the Keychain alone and keeps the
/// keys as files in `<dataDir>/dev-secrets`, readable by the user only,
/// each named `key-<SHA-256 of the address>.pgp`, so that two accounts
/// whose addresses the volume would take for one file name (they differ
/// in case, or in how a letter is encoded) never share a file
/// (`KeyFiles`). A folder that is there and cannot be read
/// is an error, never "no key". Keys are never logged or shown.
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
    /// - Parameters:
    ///   - dataDirectory: The data directory.
    ///   - namesMailbox: Whether a stored key names an address in one of
    ///     its user ids; the core's own check unless a test replaces it.
    ///     It decides whose key a file of an earlier version holds.
    /// - Returns: The store.
    public static func files(
        dataDirectory: URL,
        namesMailbox: @escaping @Sendable (Data, String) -> Bool = { key, email in
            pgpKeyNamesMailbox(secret: key, address: email)
        }
    ) -> PgpKeyStore {
        let files: KeyFiles = KeyFiles(
            folder: dataDirectory.appendingPathComponent(SecretStore.devSecretsDirectory, isDirectory: true),
            namesMailbox: namesMailbox)
        return PgpKeyStore(
            readsKeychainCertificates: false,
            reader: { email in try files.key(for: email) },
            writer: { email, key in try files.store(key, for: email) },
            remover: { email in try files.remove(for: email) })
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
/// Every key is written to `key-<SHA-256 of the address's UTF-8
/// bytes>.pgp`: two addresses that differ in any byte have two files.
///
/// Earlier versions wrote `<email>.pgp`. A development volume takes many
/// such names for one file: names that differ in case, in how an accent
/// is composed, in the order of two combining marks, or in a letter
/// that has a second code point (the Kelvin sign for `K`). So the name
/// of such a file never says which address wrote it last. Whose key it
/// holds is read from the key: a file whose name the volume could take
/// for the address's (`isOlderName`) is the address's key when the key
/// names the address in a user id, by the rule the core signs by. Such
/// a file with a key that names another address (or with bytes that are
/// no key) is not "no key": the address's own key may have been written
/// over, so reading fails (`OwnerUnknown`), the account is not taken
/// for read, and its mail is not queued unsigned. The address gets out
/// of that with a key of its own or by removing its key: a file of an
/// earlier version is no longer asked once the address has its hashed
/// file or the mark a removal leaves (`key-<SHA-256>.removed`). Such a
/// file is never written to and never deleted, so every other address
/// keeps what it holds.
///
/// Everything is decided from a listing of the folder. A folder that is
/// not there holds no keys; a folder that cannot be listed is an error,
/// since a key may be in it, and mail that should be signed must not go
/// unsigned for that.
struct KeyFiles: Sendable {
    /// A file of an earlier version could be an address's, and its key
    /// is not that address's: whether the address had a key is not known.
    struct OwnerUnknown: Error, Equatable {}

    /// The `dev-secrets` folder.
    let folder: URL

    /// Whether a stored key names an address in one of its user ids.
    let namesMailbox: @Sendable (Data, String) -> Bool

    /// The extension of the mark a removal leaves beside a file of an earlier version.
    static let removedExtension: String = "removed"

    /// The key of an address.
    ///
    /// - Parameter email: The address.
    /// - Returns: The key, or `nil` when the address has none: no file
    ///   of its own and no file of an earlier version its name fits, or
    ///   its key was removed.
    /// - Throws: When the folder cannot be listed or a file cannot be
    ///   read; `OwnerUnknown` when files of an earlier version fit the
    ///   address's name and it is not the one address the key in them names.
    func key(for email: String) throws -> Data? {
        guard Self.isUsable(email) else {
            return nil
        }
        let names: [String] = try names()
        if names.contains(hashedName(for: email)) {
            return try Data(contentsOf: file(hashedName(for: email)))
        }
        let older: [String] = olderNames(for: email, among: names)
        guard !older.isEmpty, !names.contains(removedName(for: email)) else {
            return nil
        }
        var own: Data?
        for name in older {
            let key: Data = try Data(contentsOf: file(name))
            guard namesMailbox(key, email) else {
                continue
            }
            if let own, own != key {
                // Two files, two keys that name the address: which one is not known.
                throw OwnerUnknown()
            }
            own = key
        }
        guard let own else {
            throw OwnerUnknown()
        }
        return own
    }

    /// Store the key of an address in its own file, replacing the one it has there.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - email: The address.
    /// - Throws: When the address cannot name a file, the folder cannot be
    ///   listed or made, or the file cannot be written.
    func store(_ key: Data, for email: String) throws {
        guard Self.isUsable(email) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Listed first: a folder that cannot be read is an error before anything is written.
        _ = try names()
        let target: URL = file(hashedName(for: email))
        try key.write(to: target, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// Delete the key of an address; a missing key is not an error.
    ///
    /// - Parameter email: The address.
    /// - Throws: When the folder cannot be listed, the address's file
    ///   cannot be deleted or the mark beside a file of an earlier
    ///   version cannot be written.
    func remove(for email: String) throws {
        guard Self.isUsable(email) else {
            return
        }
        let names: [String] = try names()
        // The mark first: were it written after the address's own file
        // was deleted and failed, the older file's key would be this
        // address's key again.
        if !olderNames(for: email, among: names).isEmpty, !names.contains(removedName(for: email)) {
            let mark: URL = file(removedName(for: email))
            try Data().write(to: mark, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mark.path)
        }
        if names.contains(hashedName(for: email)) {
            try FileManager.default.removeItem(at: file(hashedName(for: email)))
        }
    }

    /// The names in the folder.
    ///
    /// - Returns: The names; none when the folder is not there.
    /// - Throws: When the folder is there and cannot be listed.
    private func names() throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    /// The files of an earlier version that could be an address's.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - names: The names in the folder.
    /// - Returns: The names there that a volume could take for
    ///   `<email>.pgp`: equal once both are folded as `folded` does.
    private func olderNames(for email: String, among names: [String]) -> [String] {
        let wanted: [UInt8] = Self.folded("\(email).\(PgpKeyStore.fileExtension)")
        let own: Set<String> = [hashedName(for: email), removedName(for: email)]
        return names.filter { !own.contains($0) && Self.folded($0) == wanted }
    }

    /// A file name as a volume that ignores case and normalizes names compares it.
    ///
    /// - Parameter name: The name.
    /// - Returns: Its bytes with accents decomposed, marks in canonical
    ///   order, singletons like the Kelvin sign replaced, and case
    ///   folded. Two names a volume takes for one file are equal here;
    ///   so may be two it keeps apart, which only makes more files
    ///   count as possibly an address's.
    private static func folded(_ name: String) -> [UInt8] {
        let caseless: String = name.decomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
        return Array(caseless.decomposedStringWithCanonicalMapping.utf8)
    }

    /// A file of the folder.
    ///
    /// - Parameter name: Its name.
    /// - Returns: The file.
    private func file(_ name: String) -> URL {
        folder.appendingPathComponent(name, isDirectory: false)
    }

    /// The name under the hash of an address, `key-<SHA-256>.pgp`.
    ///
    /// - Parameter email: The address; its UTF-8 bytes are hashed, so two
    ///   addresses that differ in any byte have two files.
    /// - Returns: The name.
    private func hashedName(for email: String) -> String {
        "key-\(Self.digest(of: email)).\(PgpKeyStore.fileExtension)"
    }

    /// The name of the mark that an address no longer asks the files of an earlier version, `key-<SHA-256>.removed`.
    ///
    /// - Parameter email: The address.
    /// - Returns: The name.
    private func removedName(for email: String) -> String {
        "key-\(Self.digest(of: email)).\(Self.removedExtension)"
    }

    /// The SHA-256 of an address's UTF-8 bytes, in hex.
    ///
    /// - Parameter email: The address.
    /// - Returns: 64 hex characters.
    private static func digest(of email: String) -> String {
        SHA256.hash(data: Data(email.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether an address can name a file.
    ///
    /// - Parameter email: The address.
    /// - Returns: `false` for an empty one, one with a path separator, or a leading dot.
    private static func isUsable(_ email: String) -> Bool {
        !email.isEmpty && !email.contains("/") && !email.hasPrefix(".")
    }
}
