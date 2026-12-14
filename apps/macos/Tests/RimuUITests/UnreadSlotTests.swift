import XCTest

@testable import RimuUI

/// The message row's unread slot (Figma "Message row" 6:78, owner option A).
@MainActor
final class UnreadSlotTests: XCTestCase {
    /// The row leads with 6, a 10x32 slot, then 6 to the avatar or the content, whose own inset is 4.
    func testRowLeadingMetricsFollowFigma() {
        XCTAssertEqual(MessageRowView.SlotLayout.leadingPadding, 6)
        XCTAssertEqual(MessageRowView.SlotLayout.slotSize, CGSize(width: 10, height: 32))
        XCTAssertEqual(MessageRowView.SlotLayout.gap, 6)
        XCTAssertEqual(MessageRowView.SlotLayout.contentInset, 4)
        XCTAssertEqual(MessageRowView.SlotLayout.trailingPadding, 12)
        // The outline's inside stroke takes part in the layout: the slot sits inside it.
        XCTAssertEqual(MessageRowView.SlotLayout.leading(outlineWidth: 0), 6)
        XCTAssertEqual(MessageRowView.SlotLayout.leading(outlineWidth: 1), 7)
        XCTAssertEqual(MessageRowView.SlotLayout.leading(outlineWidth: 2), 8)
    }

    /// The slot's zigzag is the list mark scaled 1.25: 5x15 in 10x17.5, stroke 2.25.
    func testLargeZigzagIsTheRegularOneScaled() {
        let regular = ZigzagMark.metrics(of: .regular)
        let large = ZigzagMark.metrics(of: .large)
        XCTAssertEqual(large.shape, CGSize(width: 5, height: 15))
        XCTAssertEqual(large.slot, CGSize(width: 10, height: 17.5))
        XCTAssertEqual(large.line, 2.25, accuracy: 0.0001)
        XCTAssertEqual(large.shape.width, regular.shape.width * 1.25, accuracy: 0.0001)
        XCTAssertEqual(large.line, regular.line * 1.25, accuracy: 0.0001)
    }
}
