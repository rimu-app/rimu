import RimuCore
import XCTest

@testable import RimuUI

/// The marks changed on search results (`SearchMarks`).
final class SearchMarksTests: XCTestCase {
    /// A message row.
    ///
    /// - Parameters:
    ///   - isRead: Whether it is read.
    ///   - isStarred: Whether it has a star.
    /// - Returns: Message 1.
    private func row(isRead: Bool = false, isStarred: Bool = false) -> MessageRow {
        var row: MessageRow = FakeMailService.row(id: 1, read: isRead)
        row.isStarred = isStarred
        return row
    }

    /// Only what was changed is told, as it was at first.
    func testTheFlagsFromBefore() {
        var marks: SearchMarks = SearchMarks()
        XCTAssertNil(marks.before(1))
        marks.note(row(), as: row(isRead: true))
        XCTAssertEqual(marks.before(1), AssumedFlags(messageId: 1, read: false, starred: nil))
        marks.note(row(isRead: true), as: row(isRead: true, isStarred: true))
        XCTAssertEqual(marks.before(1), AssumedFlags(messageId: 1, read: false, starred: false))
        XCTAssertNil(marks.before(2))
    }

    /// A flag set back is not changed, and neither is one the search found the message with.
    func testMarksThatDoNotMatterAnyMore() {
        var marks: SearchMarks = SearchMarks()
        marks.note(row(), as: row(isStarred: true))
        marks.note(row(isStarred: true), as: row())
        XCTAssertNil(marks.before(1))
        marks.note(row(), as: row(isRead: true, isStarred: true))
        marks.forget([1])
        XCTAssertNil(marks.before(1))
    }

    /// A message changed elsewhere does not have the flags it was given here,
    /// unless it was another flag.
    func testWhetherTheMarksHold() {
        var marks: SearchMarks = SearchMarks()
        marks.note(row(), as: row(isRead: true))
        XCTAssertTrue(marks.hold(for: row(isRead: true)))
        XCTAssertTrue(marks.hold(for: row(isRead: true, isStarred: true)))
        XCTAssertFalse(marks.hold(for: row()))
    }
}
