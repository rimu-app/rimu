import XCTest

@testable import ShideCore

/// Checks that the Swift bindings reach the Rust core.
final class BridgeTests: XCTestCase {
    /// A fresh data directory opens, is empty, and reports errors as Swift errors.
    func testOpensAnEmptyStoreAndMapsErrors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shide-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let shide = try Shide.open(dataDir: dir.path, semantic: false)
        XCTAssertEqual(try shide.accounts().count, 0)
        XCTAssertEqual(try shide.search(query: "anything", offset: 0, limit: 10).total, 0)
        XCTAssertThrowsError(try shide.renderMessage(messageId: 1, allowRemote: false)) { error in
            guard case ShideError.NotFound = error else {
                return XCTFail("expected NotFound, got \(error)")
            }
        }
    }
}
