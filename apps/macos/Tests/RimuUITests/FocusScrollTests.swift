import Foundation
import XCTest

@testable import RimuUI

/// Where `n`/`p` scroll the reading pane: as much of the focused message as
/// possible is shown, also in tall threads.
final class FocusScrollTests: XCTestCase {
    /// A 600 pt viewport, 56 pt header, 12 pt margin.
    private func action(top: CGFloat, height: CGFloat = 56, viewport: CGFloat = 600) -> FocusScroll.Action {
        FocusScroll.action(viewportHeight: viewport, messageTop: top, messageHeight: height, headerHeight: 56, margin: 12)
    }

    /// The message top an anchor leads to: SwiftUI aligns the point y of the
    /// 56 pt target with the point y of the viewport.
    private func top(after action: FocusScroll.Action, viewport: CGFloat = 600) -> CGFloat? {
        switch action {
        case .none:
            return nil
        case .alignTop(let y):
            return y * (viewport - 56)
        }
    }

    /// A message fully inside the viewport is left alone.
    func testFullyVisibleMessageStays() {
        XCTAssertEqual(action(top: 0), .none)
        XCTAssertEqual(action(top: 300, height: 200), .none)
        XCTAssertEqual(action(top: 400, height: 200), .none)
    }

    /// A message that fits but ends below the viewport is brought in whole:
    /// its bottom sits the margin above the viewport's bottom.
    func testAMessageThatFitsIsShownWhole() throws {
        // The last message of a long thread: header visible, body cut off.
        let low: FocusScroll.Action = action(top: 480, height: 300)
        XCTAssertEqual(try XCTUnwrap(top(after: low)), 600 - 12 - 300, accuracy: 0.001)
        // Entirely below the viewport.
        let below: FocusScroll.Action = action(top: 4_000, height: 300)
        XCTAssertEqual(try XCTUnwrap(top(after: below)), 288, accuracy: 0.001)
    }

    /// A message that starts above the viewport goes to the top with the margin.
    func testAMessageAboveGoesToTheTop() throws {
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: -1, height: 300))), 12, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: -3_000, height: 300))), 12, accuracy: 0.001)
    }

    /// A message taller than the viewport goes to the top, wherever it was.
    func testATallMessageGoesToTheTop() throws {
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: 300, height: 2_000))), 12, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: 4_000, height: 590))), 12, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: -500, height: 2_000))), 12, accuracy: 0.001)
    }

    /// A message already at the top that is taller than the viewport is not
    /// fully visible, so it is aligned; once there, asking again changes nothing.
    func testTheDecisionSettles() throws {
        let first: FocusScroll.Action = action(top: 480, height: 300)
        let landed: CGFloat = try XCTUnwrap(top(after: first))
        XCTAssertEqual(action(top: landed, height: 300), .none)
        let tall: CGFloat = try XCTUnwrap(top(after: action(top: 300, height: 2_000)))
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: tall, height: 2_000))), tall, accuracy: 0.001)
    }

    /// Under a 52 pt pinned header a message goes below the row, not under
    /// it, and one partly under the row is not fully visible.
    func testThePinnedHeaderCoversNoMessage() throws {
        func action(top: CGFloat, height: CGFloat) -> FocusScroll.Action {
            FocusScroll.action(
                viewportHeight: 600, messageTop: top, messageHeight: height, headerHeight: 56, topInset: 52, margin: 12)
        }
        XCTAssertEqual(action(top: 52, height: 300), .none)
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: 20, height: 300))), 64, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: 300, height: 2_000))), 64, accuracy: 0.001)
        // Fits below the row with both margins, or not.
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: 480, height: 524))), 64, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(top(after: action(top: 480, height: 300))), 288, accuracy: 0.001)
    }

    /// Nothing measured yet: nothing to decide.
    func testUnmeasuredViewportDoesNothing() {
        XCTAssertEqual(action(top: 900, viewport: 0), .none)
    }

    /// A viewport too small for the header and margin aligns the tops.
    func testTinyViewportAlignsTop() {
        XCTAssertEqual(action(top: 200, viewport: 50), .alignTop(anchorY: 0))
    }
}
