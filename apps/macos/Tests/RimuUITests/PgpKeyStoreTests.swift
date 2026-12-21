import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Where OpenPGP secret keys are kept: files in a development run's data
/// directory, the Keychain for the packaged app. Never the real Keychain here.
final class PgpKeyStoreTests: XCTestCase {
    /// A temporary data directory, removed after each test.
    private var directory: URL!

    /// Create the temporary directory.
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-pgp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Remove the temporary directory.
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// A file store keeps a key in `dev-secrets`, readable by the user only, and forgets it when asked.
    func testFileStoreKeepsAndRemovesAKey() throws {
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        XCTAssertFalse(store.readsKeychainCertificates)
        XCTAssertNil(try store.key(for: "me@example.com"))

        let key: Data = Data([0, 1, 2, 255])
        try store.store(key, for: "me@example.com")
        XCTAssertEqual(try store.key(for: "me@example.com"), key)
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        let names: [String] = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(names.count, 1)
        XCTAssertFalse(names[0].contains("@"), "named by a hash of the address, not by the address")
        let file: URL = folder.appendingPathComponent(names[0])
        let mode: NSNumber? = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)

        try store.store(Data([9]), for: "me@example.com")
        XCTAssertEqual(try store.key(for: "me@example.com"), Data([9]), "a second key replaces the first")

        try store.remove(for: "me@example.com")
        XCTAssertNil(try store.key(for: "me@example.com"))
        XCTAssertNoThrow(try store.remove(for: "me@example.com"), "a missing key is not an error")
    }

    /// An address that would leave the folder is refused.
    func testFileStoreRefusesPathsInAddresses() {
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        XCTAssertThrowsError(try store.store(Data([1]), for: "../evil"))
        XCTAssertThrowsError(try store.store(Data([1]), for: ".hidden"))
        XCTAssertNil(try store.key(for: "../evil"))
    }

    /// A run on another data directory never uses the Keychain; the packaged app on its own data does.
    func testTheLiveStoreFollowsTheDataDirectory() {
        let development: PgpKeyStore = PgpKeyStore.live(
            dataDirectory: directory, environment: [DataDirectory.environmentKey: directory.path])
        XCTAssertFalse(development.readsKeychainCertificates)
        let packaged: PgpKeyStore = PgpKeyStore.live(dataDirectory: directory, environment: [:])
        XCTAssertTrue(packaged.readsKeychainCertificates)
    }

    /// The store without storage keeps nothing.
    func testTheEmptyStoreKeepsNothing() throws {
        let store: PgpKeyStore = PgpKeyStore.none()
        try store.store(Data([1]), for: "me@example.com")
        XCTAssertNil(try store.key(for: "me@example.com"))
        XCTAssertFalse(store.readsKeychainCertificates)
    }

    // MARK: Addresses that a volume takes for one file name

    /// The names in `dev-secrets`.
    private func storedNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("dev-secrets").path).sorted()
    }

    /// Two accounts whose addresses differ only in case, and one whose
    /// accented letter is typed as two characters, each keep their own
    /// key through two writes, a fresh load and the removal of any of them.
    func testAddressesThatDifferInCaseOrCompositionKeepSeparateKeys() throws {
        let lower: String = "r\u{e9}mi@domain.test"
        let upper: String = "R\u{e9}mi@domain.test"
        let decomposed: String = "re\u{301}mi@domain.test"
        let keys: [(String, Data)] = [(lower, Data("key of lower".utf8)), (upper, Data("key of upper".utf8)),
            (decomposed, Data("key of decomposed".utf8))]
        for removed in keys.map(\.0) {
            let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
            for (email, key) in keys {
                try store.store(key, for: email)
            }
            XCTAssertEqual(try storedNames().count, keys.count, "one file each")
            // A fresh load reads each address's own key.
            let fresh: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
            for (email, key) in keys {
                XCTAssertEqual(try fresh.key(for: email), key, "the key of \(Array(email.utf8))")
            }
            // Removing one leaves the others' bytes as they were.
            try fresh.remove(for: removed)
            for (email, key) in keys {
                let expected: Data? = email.utf8.elementsEqual(removed.utf8) ? nil : key
                XCTAssertEqual(try fresh.key(for: email), expected)
            }
            for (email, _) in keys {
                try fresh.remove(for: email)
            }
            XCTAssertEqual(try storedNames(), [])
        }
    }

    /// A key file written before each address had its own file belongs
    /// to the address whose letters its name has: it is read for that
    /// address alone, and nothing done for an address that differs in
    /// case overwrites or deletes it. (Letters that can be typed one way
    /// only: the name says which address wrote the file.)
    func testAKeyFileFromBeforeStaysWithTheAddressItIsNamedAfter() throws {
        let lower: String = "\u{433}\u{43b}\u{435}\u{431}@domain.test"
        let upper: String = "\u{413}\u{43b}\u{435}\u{431}@domain.test"
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old: Data = Data("the key of lower, from before".utf8)
        try old.write(to: folder.appendingPathComponent("\(lower).pgp"))
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)

        XCTAssertEqual(try store.key(for: lower), old, "read where it was")
        XCTAssertNil(try store.key(for: upper), "not the other address's key")

        // The other address gets a key, then loses it: the old file is untouched.
        let new: Data = Data("the key of upper".utf8)
        try store.store(new, for: upper)
        XCTAssertEqual(try store.key(for: upper), new)
        XCTAssertEqual(try store.key(for: lower), old)
        try store.remove(for: upper)
        XCTAssertNil(try store.key(for: upper))
        XCTAssertEqual(try store.key(for: lower), old)

        // Its own address gets a new key beside it and removes that:
        // the file from before is never written to or deleted.
        let file: URL = folder.appendingPathComponent("\(lower).pgp")
        try store.store(Data("newer".utf8), for: lower)
        XCTAssertEqual(try PgpKeyStore.files(dataDirectory: directory).key(for: lower), Data("newer".utf8))
        XCTAssertEqual(try Data(contentsOf: file), old)
        try store.remove(for: lower)
        XCTAssertNil(try PgpKeyStore.files(dataDirectory: directory).key(for: lower), "the older key does not come back")
        XCTAssertEqual(try Data(contentsOf: file), old)
    }

    /// A real key for an address, from a core of the test's own.
    ///
    /// - Parameters:
    ///   - service: The core.
    ///   - email: The address the key names.
    /// - Returns: The key with its secret half.
    private func realKey(_ service: RimuMailService, for email: String) throws -> NewPgpKey {
        try XCTUnwrap(service.generatePgpKey(name: "R\u{e9}mi", email: email))
    }

    /// The key id of stored bytes, as the core reads them.
    ///
    /// - Parameters:
    ///   - service: The core.
    ///   - bytes: What the store returned.
    /// - Returns: The key id, or `nil` for no bytes or bytes that are not a key.
    private func keyID(_ service: RimuMailService, of bytes: Data?) -> String? {
        guard let bytes, case .imported(let key) = service.importPgpKey(bytes: bytes, passphrase: nil) else {
            return nil
        }
        return key.info.keyId
    }

    /// Pairs of addresses the volume takes for one file name though
    /// their bytes differ and the core takes them for two mailboxes: an
    /// accent composed or not, two combining marks in either order, and
    /// `K` as the letter or as the Kelvin sign.
    private static let sameFileName: [(String, String)] = [
        ("r\u{e9}mi@legacy.example", "re\u{301}mi@legacy.example"),
        ("q\u{323}\u{301}@other.test", "q\u{301}\u{323}@other.test"),
        ("K@further.test", "\u{212a}@further.test"),
    ]

    /// A file from before whose name fits two addresses is shared: it
    /// is read for both, and neither a new key nor a removal for one of
    /// them touches it. Each address's new key goes to its own file, a
    /// removal does not bring the older key back, and the other address
    /// keeps reading what it read. Checked for every pair, in both
    /// orders, with real keys, by key id, through a store opened anew at
    /// every step.
    func testAFileSharedByTwoSpellingsIsNeverWrittenOrDeleted() throws {
        let coreDirectory: URL = directory.appendingPathComponent("core")
        let service: RimuMailService = try RimuMailService.open(dataDirectory: coreDirectory, semantic: false)
        for (one, other) in Self.sameFileName {
            XCTAssertFalse(sameMailbox(one: one, other: other), "two mailboxes to the core")
            try checkSharedFile(named: one, service: service, pair: (one, other))
        }
    }

    /// One pair of `testAFileSharedByTwoSpellingsIsNeverWrittenOrDeleted`.
    ///
    /// - Parameters:
    ///   - composed: The address the file from before is named after.
    ///   - service: A core, for real keys.
    ///   - pair: The two addresses.
    private func checkSharedFile(named composed: String, service: RimuMailService, pair: (String, String)) throws {
        let decomposed: String = pair.1
        let legacy: NewPgpKey = try realKey(service, for: composed)
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        let legacyFile: URL = folder.appendingPathComponent("\(composed).pgp")

        for (first, second) in [(composed, decomposed), (decomposed, composed)] {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try legacy.secret.write(to: legacyFile)
            /// A store opened anew.
            func store() -> PgpKeyStore {
                PgpKeyStore.files(dataDirectory: directory)
            }
            /// The key ids the two spellings read now, and the shared file's bytes are as seeded.
            func ids(_ line: UInt = #line) throws -> [String?] {
                XCTAssertEqual(try Data(contentsOf: legacyFile), legacy.secret, "the shared file is as it was", line: line)
                return [keyID(service, of: try store().key(for: first)), keyID(service, of: try store().key(for: second))]
            }
            let old: String = legacy.info.keyId
            XCTAssertEqual(try ids(), [old, old], "both spellings read the file from before")

            // The first spelling gets a key of its own.
            let firstKey: NewPgpKey = try realKey(service, for: first)
            try store().store(firstKey.secret, for: first)
            XCTAssertEqual(try ids(), [firstKey.info.keyId, old])
            // Replacing it again stays with that spelling.
            let newer: NewPgpKey = try realKey(service, for: first)
            try store().store(newer.secret, for: first)
            XCTAssertEqual(try ids(), [newer.info.keyId, old])

            // Removing it: no key for the first (the older one does not
            // come back), the second reads on.
            try store().remove(for: first)
            XCTAssertEqual(try ids(), [nil, old])
            XCTAssertNoThrow(try store().remove(for: first), "removing twice is not an error")
            XCTAssertEqual(try ids(), [nil, old])

            // The second spelling gets its own key and removes it.
            let secondKey: NewPgpKey = try realKey(service, for: second)
            try store().store(secondKey.secret, for: second)
            XCTAssertEqual(try ids(), [nil, secondKey.info.keyId])
            try store().remove(for: second)
            XCTAssertEqual(try ids(), [nil, nil])

            // A key after a removal is that spelling's alone.
            try store().store(firstKey.secret, for: first)
            XCTAssertEqual(try ids(), [firstKey.info.keyId, nil])
        }
    }

    /// A removal for a spelling that never had its own key leaves the
    /// shared file to the other spelling.
    func testRemovingForOneSpellingLeavesTheSharedFileToTheOther() throws {
        let composed: String = "r\u{e9}mi@legacy.example"
        let decomposed: String = "re\u{301}mi@legacy.example"
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old: Data = Data("the key from before".utf8)
        try old.write(to: folder.appendingPathComponent("\(composed).pgp"))
        for (removed, other) in [(decomposed, composed), (composed, decomposed)] {
            let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
            try store.remove(for: removed)
            XCTAssertNil(try PgpKeyStore.files(dataDirectory: directory).key(for: removed))
            XCTAssertEqual(try PgpKeyStore.files(dataDirectory: directory).key(for: other), old)
            // Start over for the other order.
            for name in try storedNames() where name.hasSuffix(".\(KeyFiles.removedExtension)") {
                try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    // MARK: A folder that cannot be read

    /// A `dev-secrets` folder that is there and cannot be read is an
    /// error for reading, storing and removing, never "no key"; with
    /// access back the key is read again. A folder that is not there
    /// yet holds no keys.
    func testAFolderThatCannotBeReadIsAnErrorNotAMissingKey() throws {
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)
        XCTAssertNil(try store.key(for: "me@example.com"), "no folder yet: no key")
        XCTAssertNil(try store.key(for: "r\u{e9}mi@example.com"))
        XCTAssertNoThrow(try store.remove(for: "me@example.com"))

        let key: Data = Data("a key".utf8)
        try store.store(key, for: "me@example.com")
        try store.store(key, for: "r\u{e9}mi@example.com")
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        for email in ["me@example.com", "r\u{e9}mi@example.com", "nobody@example.com"] {
            XCTAssertThrowsError(try store.key(for: email), "reading for \(email)")
            XCTAssertThrowsError(try store.remove(for: email), "removing for \(email)")
            XCTAssertThrowsError(try store.store(key, for: email), "storing for \(email)")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(try store.key(for: "me@example.com"), key)
        XCTAssertEqual(try store.key(for: "r\u{e9}mi@example.com"), key)
        XCTAssertNil(try store.key(for: "nobody@example.com"))
    }

    /// An address in lower-case ASCII keeps its plain file name unless a
    /// file from before, named for an address in another case, has it.
    func testAPlainAddressDoesNotTakeAnotherAddresssFile() throws {
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old: Data = Data("the key of Anna".utf8)
        try old.write(to: folder.appendingPathComponent("Anna@example.com.pgp"))
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)

        XCTAssertNil(try store.key(for: "anna@example.com"))
        XCTAssertEqual(try store.key(for: "Anna@example.com"), old)
        try store.store(Data("the key of anna".utf8), for: "anna@example.com")
        XCTAssertEqual(try store.key(for: "Anna@example.com"), old, "not overwritten")
        XCTAssertEqual(try store.key(for: "anna@example.com"), Data("the key of anna".utf8))
        try store.remove(for: "anna@example.com")
        XCTAssertEqual(try store.key(for: "Anna@example.com"), old, "not deleted")
    }
}
