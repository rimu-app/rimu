import Foundation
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
        let file: URL = directory.appendingPathComponent("dev-secrets/me@example.com.pgp")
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
    /// address alone, and nothing done for the other address overwrites
    /// or deletes it.
    func testAKeyFileFromBeforeStaysWithTheAddressItIsNamedAfter() throws {
        let lower: String = "r\u{e9}mi@domain.test"
        let upper: String = "R\u{e9}mi@domain.test"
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

        // Its own address replaces and removes it.
        try store.store(Data("newer".utf8), for: lower)
        XCTAssertEqual(try PgpKeyStore.files(dataDirectory: directory).key(for: lower), Data("newer".utf8))
        XCTAssertEqual(try storedNames().count, 1, "replaced in place")
        try store.remove(for: lower)
        XCTAssertNil(try store.key(for: lower))
        XCTAssertEqual(try storedNames(), [])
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
