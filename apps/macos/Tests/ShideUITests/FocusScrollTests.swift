import Foundation
import XCTest

@testable import ShideUI

/// Where `n`/`p` scroll the reading pane: the focused message's header must
/// end up fully visible, near the top, also in tall threads.
final class FocusScrollTests: XCTestCase {
    /// A 600 pt viewport, 56 pt header, 12 pt margin.
    private func action(headerTop: CGFloat, viewport: CGFloat = 600) -> FocusScroll.Action {
        FocusScroll.action(viewportHeight: viewport, headerTop: headerTop, headerHeight: 56, margin: 12)
    }

    /// A header fully inside the viewport is left alone.
    func testFullyVisibleHeaderStays() {
        XCTAssertEqual(action(headerTop: 0), .none)
        XCTAssertEqual(action(headerTop: 300), .none)
        XCTAssertEqual(action(headerTop: 544), .none)
    }

    /// Below the viewport (also only partly visible at the bottom) or above
    /// it: the header goes to the top with the margin.
    func testHiddenHeaderGoesToTheTop() {
        let expected: FocusScroll.Action = .alignTop(anchorY: 12.0 / (600 - 56))
        XCTAssertEqual(action(headerTop: 545), expected)
        XCTAssertEqual(action(headerTop: 4_000), expected)
        XCTAssertEqual(action(headerTop: -1), expected)
        XCTAssertEqual(action(headerTop: -3_000), expected)
    }

    /// The anchor puts the header's top exactly `margin` below the viewport top.
    func testAnchorPlacesTheHeaderAtTheMargin() throws {
        guard case .alignTop(let y) = action(headerTop: 900, viewport: 800) else {
            return XCTFail("expected a scroll")
        }
        // SwiftUI aligns the point y of the header with the point y of the viewport.
        XCTAssertEqual(y * 800 - y * 56, 12, accuracy: 0.001)
    }

    /// Nothing measured yet: nothing to decide.
    func testUnmeasuredViewportDoesNothing() {
        XCTAssertEqual(action(headerTop: 900, viewport: 0), .none)
    }

    /// A viewport too small for the header and margin aligns the header's top with the viewport's.
    func testTinyViewportAlignsTop() {
        XCTAssertEqual(action(headerTop: 200, viewport: 50), .alignTop(anchorY: 0))
    }
}
