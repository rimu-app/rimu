import Foundation
import XCTest

@testable import RimuUI

/// When the reading pane scrolls to keep an open quick reply's Send row in
/// view: as the box grows under a reader who can see its end, and at every
/// change of the text, but never under a reader who scrolled away to read.
final class QuickReplyFollowTests: XCTestCase {
    /// A new line of text makes the box taller: the pane follows when the
    /// box's end was visible before it grew.
    func testGrowthIsFollowedWhenTheEndWasVisible() {
        XCTAssertTrue(
            QuickReplyFollow.followsGrowth(oldBottom: 576, oldHeight: 200, newHeight: 222, viewportHeight: 600))
        // The end exactly at the visible area's edge counts as visible.
        XCTAssertTrue(
            QuickReplyFollow.followsGrowth(oldBottom: 600, oldHeight: 200, newHeight: 222, viewportHeight: 600))
        XCTAssertTrue(
            QuickReplyFollow.followsGrowth(oldBottom: 600.5, oldHeight: 200, newHeight: 222, viewportHeight: 600))
    }

    /// A box taller than the visible area is followed too: its end was in view.
    func testGrowthOfABoxTallerThanTheViewportIsFollowed() {
        XCTAssertTrue(
            QuickReplyFollow.followsGrowth(oldBottom: 276, oldHeight: 420, newHeight: 442, viewportHeight: 300))
    }

    /// The reader scrolled up to read the message: recipients wrapping or an
    /// attachment arriving must not pull the pane down.
    func testGrowthIsNotFollowedAfterScrollingAway() {
        XCTAssertFalse(
            QuickReplyFollow.followsGrowth(oldBottom: 900, oldHeight: 200, newHeight: 222, viewportHeight: 600))
        XCTAssertFalse(
            QuickReplyFollow.followsGrowth(oldBottom: 602, oldHeight: 200, newHeight: 222, viewportHeight: 600))
    }

    /// A box that got shorter or only moved (a scroll) needs no scroll.
    func testShrinkingOrMovingIsNotFollowed() {
        XCTAssertFalse(
            QuickReplyFollow.followsGrowth(oldBottom: 576, oldHeight: 222, newHeight: 200, viewportHeight: 600))
        XCTAssertFalse(
            QuickReplyFollow.followsGrowth(oldBottom: 576, oldHeight: 200, newHeight: 200, viewportHeight: 600))
        // Less than a point: rounding, not a new row.
        XCTAssertFalse(
            QuickReplyFollow.followsGrowth(oldBottom: 576, oldHeight: 200, newHeight: 200.4, viewportHeight: 600))
    }

    /// Nothing is followed before the visible area is measured.
    func testNothingIsFollowedBeforeTheViewportIsMeasured() {
        XCTAssertFalse(
            QuickReplyFollow.followsGrowth(oldBottom: 0, oldHeight: 200, newHeight: 222, viewportHeight: 0))
        XCTAssertFalse(QuickReplyFollow.followsTyping(bottom: 900, viewportHeight: 0))
        XCTAssertFalse(QuickReplyFollow.followsTyping(bottom: nil, viewportHeight: 600))
    }

    /// A keystroke brings the box's end back when it lies below the visible
    /// area (the reader had scrolled away), and leaves a visible end alone.
    func testTypingBringsAHiddenEndBack() {
        XCTAssertTrue(QuickReplyFollow.followsTyping(bottom: 900, viewportHeight: 600))
        XCTAssertTrue(QuickReplyFollow.followsTyping(bottom: 602, viewportHeight: 600))
        XCTAssertFalse(QuickReplyFollow.followsTyping(bottom: 576, viewportHeight: 600))
        XCTAssertFalse(QuickReplyFollow.followsTyping(bottom: 600.5, viewportHeight: 600))
    }
}
