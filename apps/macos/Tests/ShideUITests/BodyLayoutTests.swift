import XCTest

@testable import ShideUI

/// The message body keeps its space while it loads.
final class BodyLayoutTests: XCTestCase {
    /// A first visit reserves the placeholder, stays hidden through the
    /// measuring collapse, and shows at the measured height.
    func testFirstVisitReservesSpaceAndAppearsOnceMeasured() {
        var layout: BodyLayout = BodyLayout(cachedHeight: nil)
        XCTAssertEqual(layout.shownHeight, BodyLayout.placeholderHeight)
        XCTAssertFalse(layout.isReady)

        XCTAssertNil(layout.report(1), "the collapse is not a result")
        XCTAssertEqual(layout.shownHeight, BodyLayout.placeholderHeight, "the layout does not shrink while measuring")
        XCTAssertFalse(layout.isReady)

        XCTAssertEqual(layout.report(640), 640)
        XCTAssertEqual(layout.shownHeight, 640)
        XCTAssertEqual(layout.webHeight, 640)
        XCTAssertTrue(layout.isReady)
    }

    /// A later visit gets its measured height from the start, and a
    /// re-measure (width change) keeps that height while collapsed.
    func testKnownHeightIsReservedAndKeptWhileRemeasuring() {
        var layout: BodyLayout = BodyLayout(cachedHeight: 500)
        XCTAssertEqual(layout.shownHeight, 500)
        XCTAssertEqual(layout.report(500), 500)
        XCTAssertNil(layout.report(1))
        XCTAssertEqual(layout.shownHeight, 500)
        XCTAssertTrue(layout.isReady)
        XCTAssertEqual(layout.report(540), 540)
        XCTAssertEqual(layout.shownHeight, 540)
    }

    /// Heights are kept per message and document, and the oldest are dropped.
    @MainActor
    func testCacheKeepsHeightsPerDocumentUpToItsLimit() {
        let cache: BodyHeightCache = BodyHeightCache(limit: 2)
        let blocked: BodyHeightCache.Key = BodyHeightCache.Key(messageID: 1, document: "<p>blocked</p>")
        let allowed: BodyHeightCache.Key = BodyHeightCache.Key(messageID: 1, document: "<p>with images</p>")
        cache.store(100, for: blocked)
        cache.store(300, for: allowed)
        XCTAssertEqual(cache.height(for: blocked), 100)
        XCTAssertEqual(cache.height(for: allowed), 300)
        cache.store(120, for: blocked)
        XCTAssertEqual(cache.height(for: blocked), 120, "an update replaces the height")

        cache.store(50, for: BodyHeightCache.Key(messageID: 2, document: "x"))
        XCTAssertNil(cache.height(for: blocked), "the oldest entry is dropped")
        XCTAssertEqual(cache.height(for: allowed), 300)
    }
}
