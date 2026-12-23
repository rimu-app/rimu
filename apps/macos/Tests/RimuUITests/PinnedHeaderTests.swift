import XCTest

@testable import RimuUI

/// Which message the reading pane's pinned header names and answers.
final class PinnedHeaderTests: XCTestCase {
    /// The last expanded message that has gone under the row is the one being read.
    func testTheLastPassedMessageIsBeingRead() {
        XCTAssertEqual(PinnedHeader.messageID(expanded: [3, 5, 8], passed: [3]), 3)
        XCTAssertEqual(PinnedHeader.messageID(expanded: [3, 5, 8], passed: [3, 5]), 5)
        XCTAssertEqual(PinnedHeader.messageID(expanded: [3, 5, 8], passed: [3, 5, 8]), 8)
    }

    /// While only collapsed rows have gone under it, it is about the first expanded message.
    func testBeforeTheFirstExpandedMessage() {
        XCTAssertEqual(PinnedHeader.messageID(expanded: [5, 8], passed: []), 5)
    }

    /// A message that was collapsed since is not the one being read.
    func testACollapsedMessageIsNotBeingRead() {
        XCTAssertEqual(PinnedHeader.messageID(expanded: [3, 8], passed: [3, 5]), 3)
    }

    /// No expanded message: none to answer.
    func testNoExpandedMessage() {
        XCTAssertNil(PinnedHeader.messageID(expanded: [], passed: []))
    }
}
