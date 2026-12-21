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
/// differences (`KeyFiles`). A folder that is there and cannot be read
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
    /// - Parameter dataDirectory: The data directory.
    /// - Returns: The store.
    public static func files(dataDirectory: URL) -> PgpKeyStore {
        let files: KeyFiles = KeyFiles(
            folder: dataDirectory.appendingPathComponent(SecretStore.devSecretsDirectory, isDirectory: true))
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
/// A development volume usually ignores case and how an accented letter
/// is composed: `Rémi@x.pgp` and `rémi@x.pgp` are one file there. So only
/// an address in lower-case ASCII is kept under its own name,
/// `<email>.pgp`; any other is kept as `key-<SHA-256 of its UTF-8
/// bytes>.pgp`.
///
/// Files written before this rule all have the form `<email>.pgp`. Such
/// a file belongs to the address whose letters its name has, case and
/// all. When that address has an accented letter that can be typed two
/// ways, the name cannot say which of the two spellings wrote the file
/// (the system writes both names the same): the file is then shared. A
/// shared file is read for either spelling until that spelling has a key
/// of its own or removed its key, and is never written to or deleted:
/// a new key goes to the spelling's own file, and a removal leaves a
/// mark (`key-<SHA-256>.removed`) that this spelling no longer reads the
/// shared file, so the other spelling keeps its key and the older key
/// does not come back for this one.
///
/// Everything is decided from a listing of the folder. A folder that is
/// not there holds no keys; a folder that cannot be listed is an error,
/// since a key may be in it, and mail that should be signed must not go
/// unsigned for that.
struct KeyFiles: Sendable {
    /// The `dev-secrets` folder.
    let folder: URL

    /// The extension of the mark a removal leaves beside a shared file.
    static let removedExtension: String = "removed"

    /// The key of an address.
    ///
    /// - Parameter email: The address.
    /// - Returns: The key, or `nil` when the address has none.
    /// - Throws: When the folder cannot be listed or the key's file cannot be read.
    func key(for email: String) throws -> Data? {
        guard Self.isUsable(email) else {
            return nil
        }
        let names: [String] = try names()
        if names.contains(hashedName(for: email)) {
            return try Data(contentsOf: file(hashedName(for: email)))
        }
        switch named(email, among: names) {
        case .own:
            return try Data(contentsOf: namedFile(for: email))
        case .shared:
            return names.contains(removedName(for: email)) ? nil : try Data(contentsOf: namedFile(for: email))
        case .free, .others:
            return nil
        }
    }

    /// Store the key of an address, replacing the one it has.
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
        let names: [String] = try names()
        let target: URL
        if names.contains(hashedName(for: email)) {
            target = file(hashedName(for: email))
        } else {
            switch named(email, among: names) {
            case .own:
                target = namedFile(for: email)
            case .free:
                let plain: Bool = email.utf8.allSatisfy { $0 < 0x80 } && email == email.lowercased()
                target = plain ? namedFile(for: email) : file(hashedName(for: email))
            case .shared, .others:
                target = file(hashedName(for: email))
            }
        }
        try key.write(to: target, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// Delete the key of an address; a missing key is not an error.
    ///
    /// - Parameter email: The address.
    /// - Throws: When the folder cannot be listed, or a file cannot be
    ///   deleted or the mark beside a shared file cannot be written.
    func remove(for email: String) throws {
        guard Self.isUsable(email) else {
            return
        }
        let names: [String] = try names()
        // The mark first: were it written after the address's own file
        // was deleted and failed, the shared file's older key would be
        // this address's key again.
        switch named(email, among: names) {
        case .own:
            try FileManager.default.removeItem(at: namedFile(for: email))
        case .shared:
            if !names.contains(removedName(for: email)) {
                let mark: URL = file(removedName(for: email))
                try Data().write(to: mark, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mark.path)
            }
        case .free, .others:
            break
        }
        if names.contains(hashedName(for: email)) {
            try FileManager.default.removeItem(at: file(hashedName(for: email)))
        }
    }

    /// What the folder holds under an address's own name.
    private enum Named {
        /// Nothing: the name is free.
        case free
        /// A file with the address's very letters, and the address can be typed one way only: its key.
        case own
        /// A file with the address's letters, which another spelling of the same letters may have written.
        case shared
        /// A file whose name differs in case: another address's key.
        case others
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

    /// Look for a file named after an address.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - names: The names in the folder.
    /// - Returns: Whether the name is free, this address's, shared with
    ///   another spelling, or taken by an address that differs in case.
    ///   The volume gives names back with accented letters decomposed,
    ///   so both sides are compared decomposed; case is compared exactly.
    private func named(_ email: String, among names: [String]) -> Named {
        let wanted: String = "\(email).\(PgpKeyStore.fileExtension)"
        let exact: [UInt8] = Array(wanted.decomposedStringWithCanonicalMapping.utf8)
        let folded: [UInt8] = Array(wanted.decomposedStringWithCanonicalMapping.lowercased().utf8)
        var taken: Bool = false
        for name in names {
            let decomposed: String = name.decomposedStringWithCanonicalMapping
            if Array(decomposed.utf8) == exact {
                // One spelling only when composing and decomposing give the same bytes.
                let composed: String = email.precomposedStringWithCanonicalMapping
                let oneSpelling: Bool = composed.utf8.elementsEqual(email.decomposedStringWithCanonicalMapping.utf8)
                return oneSpelling ? .own : .shared
            }
            if Array(decomposed.lowercased().utf8) == folded {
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
        file("\(email).\(PgpKeyStore.fileExtension)")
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

    /// The name of the mark that an address no longer reads a shared file, `key-<SHA-256>.removed`.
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
