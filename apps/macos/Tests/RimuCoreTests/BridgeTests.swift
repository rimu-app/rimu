import XCTest

@testable import RimuCore

/// Checks that the Swift bindings reach the Rust core.
final class BridgeTests: XCTestCase {
    /// A fresh data directory opens, is empty, and reports errors as Swift errors.
    func testOpensAnEmptyStoreAndMapsErrors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rimu = try Rimu.open(dataDir: dir.path, semantic: false)
        XCTAssertEqual(try rimu.accounts().count, 0)
        XCTAssertEqual(try rimu.search(query: "anything", offset: 0, limit: 10).total, 0)
        XCTAssertThrowsError(try rimu.renderMessage(messageId: 1, allowRemote: false)) { error in
            guard case RimuError.NotFound = error else {
                return XCTFail("expected NotFound, got \(error)")
            }
        }
    }
}
