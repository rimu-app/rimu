import CoreGraphics
import XCTest

@testable import RimuUI

/// The scale a fitted message body is shown at, and which scroll gestures a
/// body that scrolls sideways takes.
final class BodyFitTests: XCTestCase {
    /// Content no wider than the view is shown as it is.
    func testContentThatFitsIsNotScaled() {
        XCTAssertEqual(BodyFit.fit(contentWidth: 400, viewWidth: 600), .natural)
        XCTAssertEqual(BodyFit.fit(contentWidth: 600, viewWidth: 600), .natural)
        XCTAssertEqual(BodyFit.natural, BodyFit(scale: 1, scrollsSideways: false))
    }

    /// A rounding difference between the two measured widths is not an overflow.
    func testContentWithinTheToleranceIsNotScaled() {
        XCTAssertEqual(BodyFit.fit(contentWidth: 600 + BodyFit.tolerance, viewWidth: 600), .natural)
    }

    /// Slightly wider content is zoomed out by the ratio of the widths.
    func testSlightlyWiderContentIsScaledByTheRatio() {
        let fit: BodyFit = BodyFit.fit(contentWidth: 640, viewWidth: 560)
        XCTAssertEqual(fit.scale, 0.875, accuracy: 0.0001)
        XCTAssertFalse(fit.scrollsSideways)
        let atFloor: BodyFit = BodyFit.fit(contentWidth: 1000, viewWidth: 600)
        XCTAssertEqual(atFloor.scale, 0.6, accuracy: 0.0001)
        XCTAssertFalse(atFloor.scrollsSideways, "exactly at the smallest scale the content still fits")
    }

    /// Much wider content stays at the smallest scale and scrolls sideways.
    func testMuchWiderContentStopsAtTheFloorAndScrolls() {
        XCTAssertEqual(BodyFit.minimumScale, 0.6)
        XCTAssertEqual(BodyFit.fit(contentWidth: 1100, viewWidth: 500), BodyFit(scale: 0.6, scrollsSideways: true))
        XCTAssertEqual(BodyFit.fit(contentWidth: 100_000, viewWidth: 500), BodyFit(scale: 0.6, scrollsSideways: true))
    }

    /// Zero, negative and non-finite widths leave the body as it is.
    func testInvalidWidthsAreNotScaled() {
        let invalid: [(CGFloat, CGFloat)] = [
            (0, 600), (1100, 0), (0, 0), (-5, 600), (1100, -1), (.nan, 600), (1100, .nan), (.infinity, 600), (1100, .infinity),
        ]
        for (contentWidth, viewWidth): (CGFloat, CGFloat) in invalid {
            XCTAssertEqual(
                BodyFit.fit(contentWidth: contentWidth, viewWidth: viewWidth), .natural, "\(contentWidth) in \(viewWidth)")
        }
    }

    /// The scale is never above 1 and never below the floor.
    func testScaleStaysInRange() {
        for contentWidth: CGFloat in stride(from: 10, through: 5000, by: 37) {
            let scale: CGFloat = BodyFit.fit(contentWidth: contentWidth, viewWidth: 640).scale
            XCTAssertLessThanOrEqual(scale, 1)
            XCTAssertGreaterThanOrEqual(scale, BodyFit.minimumScale)
        }
    }

    /// Content that is still too wide once zoomed out scrolls sideways.
    func testContentStillTooWideAfterScalingScrolls() {
        let fit: BodyFit = BodyFit(scale: 0.75, scrollsSideways: false)
        XCTAssertEqual(fit.checked(scaledContentWidth: 600, viewWidth: 600), fit)
        XCTAssertEqual(fit.checked(scaledContentWidth: 600.5, viewWidth: 600), fit)
        XCTAssertEqual(
            fit.checked(scaledContentWidth: 900, viewWidth: 600), BodyFit(scale: 0.75, scrollsSideways: true))
        XCTAssertEqual(fit.checked(scaledContentWidth: .nan, viewWidth: 600), fit)
        let scrolling: BodyFit = BodyFit(scale: 0.6, scrollsSideways: true)
        XCTAssertEqual(scrolling.checked(scaledContentWidth: 100, viewWidth: 600), scrolling, "sideways scrolling is never taken back")
    }

    /// A gesture that starts sideways is the body's until the next one starts.
    func testSidewaysGestureStaysWithTheBody() {
        var latch: SidewaysScrollLatch = SidewaysScrollLatch()
        XCTAssertFalse(latch.takes(deltaX: 0, deltaY: 0, startsGesture: true), "nothing moved yet")
        XCTAssertTrue(latch.takes(deltaX: 6, deltaY: 1, startsGesture: false))
        XCTAssertTrue(latch.takes(deltaX: 0, deltaY: 9, startsGesture: false), "the gesture keeps its way")
        XCTAssertTrue(latch.takes(deltaX: 0, deltaY: 0, startsGesture: false), "and so does its end and momentum")
        XCTAssertFalse(latch.takes(deltaX: 1, deltaY: -8, startsGesture: true), "a new vertical gesture goes to the pane")
        XCTAssertFalse(latch.takes(deltaX: 12, deltaY: 0, startsGesture: false))
    }

    /// Every event of a plain mouse wheel is judged on its own.
    func testPlainWheelEventsAreJudgedOneByOne() {
        var latch: SidewaysScrollLatch = SidewaysScrollLatch()
        XCTAssertTrue(latch.takes(deltaX: -3, deltaY: 0, startsGesture: true))
        XCTAssertFalse(latch.takes(deltaX: 0, deltaY: 3, startsGesture: true))
        XCTAssertFalse(latch.takes(deltaX: 2, deltaY: 2, startsGesture: true), "a tie is vertical")
    }
}
