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
}
