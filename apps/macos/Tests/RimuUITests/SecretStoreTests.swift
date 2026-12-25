import Foundation
import XCTest

@testable import RimuUI

/// Password lookup: Keychain first, then the development file. Never the real Keychain.
final class SecretStoreTests: XCTestCase {
    /// A temporary data directory, removed after each test.
    private var directory: URL!

    /// Create the temporary directory with `dev-secrets`.
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-pw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("dev-secrets"),
            withIntermediateDirectories: true
        )
    }

    /// Remove the temporary directory.
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Write a development secret.
    ///
    /// - Parameters:
    ///   - contents: The file contents.
    ///   - email: The file name.
    private func writeSecret(_ contents: String, for email: String) throws {
        try contents.write(
            to: directory.appendingPathComponent("dev-secrets").appendingPathComponent(email),
            atomically: true,
            encoding: .utf8
        )
    }

    /// The Keychain wins when it has the item, and is asked with the right service and account.
    func testKeychainFirst() throws {
        try writeSecret("from-file\n", for: "me@example.com")
        let asked: LockedBox<[String]> = LockedBox([])
        let store: SecretStore = SecretStore(dataDirectory: directory, keychain: { service, account in
            asked.update { $0.append("\(service)|\(account)") }
            return "from-keychain"
        })

        XCTAssertEqual(store.secret(for: "me@example.com"), "from-keychain")
        XCTAssertEqual(asked.value, ["app.rimu.mail|me@example.com"])
    }

    /// Without a Keychain item the development file is used, trailing newlines trimmed.
    func testFileFallbackTrimsTrailingNewline() throws {
        try writeSecret("abcd efgh \n\n", for: "me@example.com")
        try writeSecret("crlf\r\n", for: "win@example.com")
        let store: SecretStore = SecretStore(dataDirectory: directory, keychain: { _, _ in nil })

        XCTAssertEqual(store.secret(for: "me@example.com"), "abcd efgh ", "only newlines are trimmed")
        XCTAssertEqual(store.secret(for: "win@example.com"), "crlf")
    }

    /// No item and no file means no password; path tricks are refused.
    func testMissingAndUnsafeNames() throws {
        try "secret".write(to: directory.appendingPathComponent("outside"), atomically: true, encoding: .utf8)
        let store: SecretStore = SecretStore(dataDirectory: directory, keychain: { _, _ in nil })

        XCTAssertNil(store.secret(for: "nobody@example.com"))
        XCTAssertNil(store.secret(for: "../outside"))
        XCTAssertNil(store.secret(for: ""))
    }

    /// An item that cannot be read is not written over with one from a
    /// former name, as a missing one is; nor by the copy at the first launch.
    func testAnUnreadableItemIsLeftAlone() {
        for isReadable in [false, true] {
            let written: LockedBox<[String]> = LockedBox([])
            let read: SecretStore.KeychainLookup = { service, _ in
                guard service == SecretStore.keychainService else {
                    return "former"
                }
                if isReadable {
                    return nil
                }
                throw SystemKeychain.ReadError(status: errSecInteractionNotAllowed)
            }
            let write: SecretStore.KeychainWriter = { service, _, _ in written.update { $0.append(service) } }
            let expected: [String] = isReadable ? [SecretStore.keychainService] : []
            let store: SecretStore = SecretStore(
                dataDirectory: directory, writer: write, remover: { _, _ in }, keychain: read)
            XCTAssertEqual(store.secret(for: "me@example.com"), "former")
            XCTAssertEqual(written.value, expected)

            written.update { $0 = [] }
            LegacyMigration.adoptKeychainItemsIfNeeded(
                preferences: MemoryPreferences(),
                keychain: LegacyMigration.Keychain(accounts: { _ in ["me@example.com"] }, read: read, write: write),
                legacyServices: [SecretStore.legacyKeychainServices[0]])
            XCTAssertEqual(written.value, expected)
        }
    }

    /// Data that is not text is an error with a reason, not a missing item.
    func testAnErrorToReadAsOneToSave() {
        XCTAssertEqual(
            SystemKeychain.ReadError(status: errSecAuthFailed).asWriteError, SystemKeychain.WriteError(status: errSecAuthFailed))
        XCTAssertEqual(
            SystemKeychain.ReadError(status: errSecSuccess).asWriteError, SystemKeychain.WriteError(status: errSecDecode))
    }

    /// An empty Keychain item falls through to the file.
    func testEmptyKeychainItemFallsThrough() throws {
        try writeSecret("file", for: "me@example.com")
        let store: SecretStore = SecretStore(dataDirectory: directory, keychain: { _, _ in "" })
        XCTAssertEqual(store.secret(for: "me@example.com"), "file")
    }
}

/// A tiny thread-safe box for values captured by `@Sendable` closures in tests.
final class LockedBox<Value>: @unchecked Sendable {
    /// Guards `stored`.
    private let lock: NSLock = NSLock()
    /// The value.
    private var stored: Value

    /// Create a box.
    ///
    /// - Parameter value: The initial value.
    init(_ value: Value) {
        stored = value
    }

    /// The current value.
    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    /// Change the value under the lock.
    ///
    /// - Parameter change: The change.
    func update(_ change: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&stored)
    }
}
