import XCTest

@testable import KitteCore

/// Checks that the Swift bindings reach the Rust core.
final class BridgeTests: XCTestCase {
    /// A fresh data directory opens, is empty, and reports errors as Swift errors.
    func testOpensAnEmptyStoreAndMapsErrors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kitte-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let kitte = try Kitte.open(dataDir: dir.path, semantic: false)
        XCTAssertEqual(try kitte.accounts().count, 0)
        XCTAssertEqual(try kitte.search(query: "anything", offset: 0, limit: 10).total, 0)
        XCTAssertThrowsError(try kitte.renderMessage(messageId: 1, allowRemote: false)) { error in
            guard case KitteError.NotFound = error else {
                return XCTFail("expected NotFound, got \(error)")
            }
        }
    }
}
