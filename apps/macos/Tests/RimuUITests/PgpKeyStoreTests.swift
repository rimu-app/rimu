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

    /// What a store opened anew reads for an address.
    private enum Read: Equatable {
        /// These bytes.
        case key(Data)
        /// No key.
        case none
        /// A file from before fits the address's name and its key is another address's.
        case ownerUnknown
    }

    /// Read an address's key from a store opened anew.
    ///
    /// - Parameter email: The address.
    /// - Returns: What the store says.
    private func read(_ email: String) throws -> Read {
        do {
            guard let key = try PgpKeyStore.files(dataDirectory: directory).key(for: email) else {
                return .none
            }
            return .key(key)
        } catch is KeyFiles.OwnerUnknown {
            return .ownerUnknown
        }
    }

    /// A core of the test's own, for real keys.
    private func makeCore() throws -> RimuMailService {
        try RimuMailService.open(dataDirectory: directory.appendingPathComponent("core"), semantic: false)
    }

    /// A key file written before each address had its own file belongs
    /// to the address its key names. An address that differs in case
    /// could have had that file too (the volume takes both names for
    /// one), and the key in it is not its own: whether it had a key is
    /// not known, which is an error and not "no key". It gets out of
    /// that with a key of its own or a removal, and nothing done for it
    /// overwrites or deletes the file.
    func testAKeyFileFromBeforeStaysWithTheAddressItsKeyNames() throws {
        let lower: String = "\u{433}\u{43b}\u{435}\u{431}@domain.test"
        let upper: String = "\u{413}\u{43b}\u{435}\u{431}@domain.test"
        let service: RimuMailService = try makeCore()
        XCTAssertFalse(sameMailbox(one: lower, other: upper), "two mailboxes to the core")
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old: Data = try realKey(service, for: lower).secret
        let file: URL = folder.appendingPathComponent("\(lower).pgp")
        try old.write(to: file)
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)

        XCTAssertEqual(try read(lower), .key(old), "read where it was")
        XCTAssertEqual(try read(upper), .ownerUnknown, "not the other address's key, and not no key")
        XCTAssertEqual(try read("other@domain.test"), .none, "an address the name does not fit has none")

        // The other address gets a key, then loses it: the old file is untouched.
        let new: Data = try realKey(service, for: upper).secret
        try store.store(new, for: upper)
        XCTAssertEqual(try read(upper), .key(new))
        XCTAssertEqual(try read(lower), .key(old))
        try store.remove(for: upper)
        XCTAssertEqual(try read(upper), .none, "removed: known to have none")
        XCTAssertEqual(try read(lower), .key(old))

        // Its own address gets a new key beside it and removes that:
        // the file from before is never written to or deleted.
        let newer: Data = try realKey(service, for: lower).secret
        try store.store(newer, for: lower)
        XCTAssertEqual(try read(lower), .key(newer))
        XCTAssertEqual(try Data(contentsOf: file), old)
        try store.remove(for: lower)
        XCTAssertEqual(try read(lower), .none, "the older key does not come back")
        XCTAssertEqual(try Data(contentsOf: file), old)
    }

    /// What the file writer of an earlier version did for two accounts
    /// whose addresses differ in the case of a letter outside ASCII:
    /// one write after the other to `<email>.pgp`. On a volume that
    /// ignores case one file is left, named after the first and holding
    /// the second's key. The second address reads its key from it, in
    /// either order of the writes; the first, whose key was written
    /// over, is not taken to have none; an unrelated address has none.
    /// Removing for the first settles it and leaves the file.
    func testAnOlderFileNamedInAnotherCaseIsReadForTheAddressItsKeyNames() throws {
        let lower: String = "r\u{e9}mi@legacy.test"
        let upper: String = "R\u{e9}mi@legacy.test"
        let service: RimuMailService = try makeCore()
        XCTAssertFalse(sameMailbox(one: lower, other: upper), "two mailboxes to the core")
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        for (first, second) in [(lower, upper), (upper, lower)] {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let firstKey: Data = try realKey(service, for: first).secret
            let secondKey: Data = try realKey(service, for: second).secret
            // As the earlier writer wrote: atomically, to the address's name.
            try firstKey.write(to: folder.appendingPathComponent("\(first).pgp"), options: [.atomic])
            try secondKey.write(to: folder.appendingPathComponent("\(second).pgp"), options: [.atomic])
            let names: [String] = try storedNames()
            let seeded: [Data] = try names.map { try Data(contentsOf: folder.appendingPathComponent($0)) }

            XCTAssertEqual(try read(second), .key(secondKey), "\(names): found by the address its key names")
            XCTAssertEqual(try read("other@legacy.test"), .none)
            if names.count == 1 {
                // The volume ignores case: the first key is gone.
                XCTAssertEqual(try read(first), .ownerUnknown, "\(names): not confirmed to have no key")
            } else {
                XCTAssertEqual(try read(first), .key(firstKey), "\(names): a volume that keeps both")
            }

            // A removal for the first address settles it; the file stays.
            try PgpKeyStore.files(dataDirectory: directory).remove(for: first)
            XCTAssertEqual(try read(first), .none)
            XCTAssertEqual(try read(second), .key(secondKey))
            // So does a key of its own.
            let own: Data = try realKey(service, for: first).secret
            try PgpKeyStore.files(dataDirectory: directory).store(own, for: first)
            XCTAssertEqual(try read(first), .key(own))
            XCTAssertEqual(try read(second), .key(secondKey))
            for (name, bytes) in zip(names, seeded) {
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), bytes, "\(name) is as it was")
            }
        }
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

    /// A file from before whose name fits two addresses is read for
    /// the one its key names; for the other, whether it had a key is not
    /// known until it has one of its own or removes its key. Neither a
    /// new key nor a removal for either touches the file. Each address's
    /// new key goes to its own file and a removal does not bring the
    /// older key back. Checked for every pair, in both orders, with
    /// real keys, by key id, through a store opened anew at every step.
    func testAFileThatFitsTwoSpellingsIsNeverWrittenOrDeleted() throws {
        let service: RimuMailService = try makeCore()
        for (one, other) in Self.sameFileName {
            XCTAssertFalse(sameMailbox(one: one, other: other), "two mailboxes to the core")
            try checkOlderFile(named: one, service: service, pair: (one, other))
        }
    }

    /// What `checkOlderFile` reads for an address: a key id, `nil` for
    /// no key, or this for a key that is not known to be the address's.
    private static let unknown: String = "owner unknown"

    /// One pair of `testAFileThatFitsTwoSpellingsIsNeverWrittenOrDeleted`.
    ///
    /// - Parameters:
    ///   - owner: The address the file from before is named after and its key names.
    ///   - service: A core, for real keys.
    ///   - pair: The two addresses.
    private func checkOlderFile(named owner: String, service: RimuMailService, pair: (String, String)) throws {
        let stranger: String = pair.1
        let legacy: NewPgpKey = try realKey(service, for: owner)
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        let legacyFile: URL = folder.appendingPathComponent("\(owner).pgp")
        let old: String = legacy.info.keyId

        for (first, second) in [(owner, stranger), (stranger, owner)] {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try legacy.secret.write(to: legacyFile)
            /// A store opened anew.
            func store() -> PgpKeyStore {
                PgpKeyStore.files(dataDirectory: directory)
            }
            /// What an address reads while it has no file and no mark of its own.
            func untouched(_ email: String) -> String? {
                email.utf8.elementsEqual(owner.utf8) ? old : Self.unknown
            }
            /// What one address reads now.
            func id(_ email: String) throws -> String? {
                switch try read(email) {
                case .key(let bytes):
                    return keyID(service, of: bytes)
                case .none:
                    return nil
                case .ownerUnknown:
                    return Self.unknown
                }
            }
            /// What the two spellings read now; the file from before is as seeded.
            func ids(_ line: UInt = #line) throws -> [String?] {
                XCTAssertEqual(try Data(contentsOf: legacyFile), legacy.secret, "the file from before is as it was", line: line)
                return [try id(first), try id(second)]
            }
            XCTAssertEqual(try ids(), [untouched(first), untouched(second)], "only the address the key names reads it")

            // The first spelling gets a key of its own.
            let firstKey: NewPgpKey = try realKey(service, for: first)
            try store().store(firstKey.secret, for: first)
            XCTAssertEqual(try ids(), [firstKey.info.keyId, untouched(second)])
            // Replacing it again stays with that spelling.
            let newer: NewPgpKey = try realKey(service, for: first)
            try store().store(newer.secret, for: first)
            XCTAssertEqual(try ids(), [newer.info.keyId, untouched(second)])

            // Removing it: no key for the first (the older one does not
            // come back), the second reads as before.
            try store().remove(for: first)
            XCTAssertEqual(try ids(), [nil, untouched(second)])
            XCTAssertNoThrow(try store().remove(for: first), "removing twice is not an error")
            XCTAssertEqual(try ids(), [nil, untouched(second)])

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
    /// file from before, and what the other spelling reads, as they were.
    func testRemovingForOneSpellingLeavesTheOlderFileToTheOther() throws {
        let composed: String = "r\u{e9}mi@legacy.example"
        let decomposed: String = "re\u{301}mi@legacy.example"
        let service: RimuMailService = try makeCore()
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old: Data = try realKey(service, for: composed).secret
        let file: URL = folder.appendingPathComponent("\(composed).pgp")
        try old.write(to: file)
        for (removed, other) in [(decomposed, composed), (composed, decomposed)] {
            let before: Read = try read(other)
            XCTAssertEqual(before, other.utf8.elementsEqual(composed.utf8) ? .key(old) : .ownerUnknown)
            try PgpKeyStore.files(dataDirectory: directory).remove(for: removed)
            XCTAssertEqual(try read(removed), .none)
            XCTAssertEqual(try read(other), before)
            XCTAssertEqual(try Data(contentsOf: file), old)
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

    /// Two spellings of an address that differ in the case of an ASCII
    /// letter are one mailbox, and a key names both: a file from before
    /// named in the other case is read for either, and a new key or a
    /// removal for one spelling leaves it as it was.
    func testAnOlderFileNamedInAnotherAsciiCaseIsReadForTheMailbox() throws {
        let service: RimuMailService = try makeCore()
        XCTAssertTrue(sameMailbox(one: "anna@example.com", other: "Anna@example.com"))
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old: Data = try realKey(service, for: "Anna@example.com").secret
        let file: URL = folder.appendingPathComponent("Anna@example.com.pgp")
        try old.write(to: file)
        let store: PgpKeyStore = PgpKeyStore.files(dataDirectory: directory)

        XCTAssertEqual(try read("anna@example.com"), .key(old))
        XCTAssertEqual(try read("Anna@example.com"), .key(old))
        let new: Data = try realKey(service, for: "anna@example.com").secret
        try store.store(new, for: "anna@example.com")
        XCTAssertEqual(try read("Anna@example.com"), .key(old), "not overwritten")
        XCTAssertEqual(try read("anna@example.com"), .key(new))
        try store.remove(for: "anna@example.com")
        XCTAssertEqual(try read("anna@example.com"), .none)
        XCTAssertEqual(try read("Anna@example.com"), .key(old), "not deleted")
        XCTAssertEqual(try Data(contentsOf: file), old)
    }

    /// Bytes in a file from before that are no key are not "no key"
    /// for the address the file is named after.
    func testAnOlderFileThatIsNoKeyIsNotNoKey() throws {
        let folder: URL = directory.appendingPathComponent("dev-secrets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a key".utf8).write(to: folder.appendingPathComponent("me@example.com.pgp"))
        XCTAssertEqual(try read("me@example.com"), .ownerUnknown)
        XCTAssertEqual(try read("you@example.com"), .none)
    }
}
