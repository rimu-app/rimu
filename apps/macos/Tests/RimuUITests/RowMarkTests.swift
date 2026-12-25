import XCTest

@testable import RimuCore
@testable import RimuUI

/// The answered and forwarded marks of message rows.
@MainActor
final class RowMarkTests: XCTestCase {
    /// A row shows the marks its message has, answered first.
    func testMarksFollowTheRow() {
        var row: MessageRow = FakeMailService.row(id: 1, read: true)
        XCTAssertEqual(RowMark.marks(of: row), [])
        row.isForwarded = true
        XCTAssertEqual(RowMark.marks(of: row), [.forwarded])
        row.isAnswered = true
        XCTAssertEqual(RowMark.marks(of: row), [.answered, .forwarded])
        XCTAssertEqual(RowMark.marks(of: row).map(\.label), ["Answered", "Forwarded"])
        XCTAssertEqual(RowMark.marks(of: row).map(\.icon), [.reply, .forward])
    }

    /// Only the current unread row has the faint look; elsewhere the line is 1.25 at 12 pt.
    func testLookFollowsTheRowsState() {
        let faint: RowMark.Look = RowMark.Look(isCurrent: true, isFilled: true, isRead: false)
        XCTAssertEqual(faint.color, Palette.textTertiary)
        XCTAssertEqual(faint.lineWidth, 1.25)
        for (isCurrent, isFilled, isRead) in [(true, true, true), (false, false, false), (false, true, false), (false, false, true)] {
            let look: RowMark.Look = RowMark.Look(isCurrent: isCurrent, isFilled: isFilled, isRead: isRead)
            XCTAssertEqual(look.color, Palette.textSecondary)
            XCTAssertEqual(look.lineWidth * 12 / 16, 1.25, accuracy: 0.001)
        }
    }
}
