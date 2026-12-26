import CoreGraphics
import XCTest

@testable import RimuUI

/// The order of an account's rules as plain values: moving and restoring a
/// rule, and following a drag.
final class RuleOrderTests: XCTestCase {
    /// A rule goes to its new place; the others keep their order.
    func testMoving() {
        XCTAssertEqual(RuleOrder.moving(1, to: 2, in: [1, 2, 3]), [2, 3, 1])
        XCTAssertEqual(RuleOrder.moving(3, to: 0, in: [1, 2, 3]), [3, 1, 2])
        XCTAssertEqual(RuleOrder.moving(2, to: 9, in: [1, 2, 3]), [1, 3, 2], "no further than the end")
        XCTAssertEqual(RuleOrder.moving(2, to: -4, in: [1, 2, 3]), [2, 1, 3])
        XCTAssertNil(RuleOrder.moving(2, to: 1, in: [1, 2, 3]), "it stays")
        XCTAssertNil(RuleOrder.moving(7, to: 1, in: [1, 2, 3]), "unknown")
    }

    /// A restored rule goes after the nearest one that ran before it, in the order of now.
    func testRestoring() {
        XCTAssertEqual(RuleOrder.restoring(9, removed: 2, before: [1, 2, 3], current: [1, 3, 9]), [1, 9, 3])
        XCTAssertEqual(RuleOrder.restoring(9, removed: 1, before: [1, 2, 3], current: [2, 3, 9]), [9, 2, 3])
        XCTAssertEqual(
            RuleOrder.restoring(9, removed: 2, before: [1, 2, 3], current: [3, 1, 9]), [3, 1, 9], "reordered since")
        XCTAssertEqual(
            RuleOrder.restoring(9, removed: 3, before: [1, 2, 3], current: [1, 4, 9]), [1, 9, 4], "its neighbour is gone")
    }

    /// The row follows the pointer within its account's rows and lands on the nearest place.
    func testDragging() {
        var drag: RuleDrag = RuleDrag(ruleID: 5, accountID: 1, start: 1, count: 4)
        XCTAssertEqual(drag.place, 1)
        drag.move(by: 26, rowHeight: 54)
        XCTAssertEqual(drag.place, 1, "less than half a row")
        drag.move(by: 28, rowHeight: 54)
        XCTAssertEqual(drag.place, 2)
        XCTAssertEqual(drag.offset, 28)
        drag.move(by: 900, rowHeight: 54)
        XCTAssertEqual(drag.offset, 108, "no further than the account's last row")
        XCTAssertEqual(drag.place, 3)
        drag.move(by: -900, rowHeight: 54)
        XCTAssertEqual(drag.offset, -54)
        XCTAssertEqual(drag.place, 0)
    }

    /// The rows between the old and the new place move one row; the gap goes where the rule lands.
    func testMakingRoom() {
        var drag: RuleDrag = RuleDrag(ruleID: 5, accountID: 1, start: 1, count: 4)
        XCTAssertEqual((0..<4).map(drag.shift(ofRowAt:)), [0, 0, 0, 0])
        drag.move(by: 108, rowHeight: 54)
        XCTAssertEqual((0..<4).map(drag.shift(ofRowAt:)), [0, 2, -1, -1])
        drag.move(by: -54, rowHeight: 54)
        XCTAssertEqual((0..<4).map(drag.shift(ofRowAt:)), [1, -1, 0, 0])
    }

    /// Every move has its title and direction.
    func testMoves() {
        XCTAssertEqual(RuleMove.allCases.map(\.title), ["Move Up", "Move Down"])
        XCTAssertEqual(RuleMove.allCases.map(\.step), [-1, 1])
    }
}
