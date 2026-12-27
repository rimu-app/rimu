import CoreGraphics
import XCTest

@testable import RimuUI

/// The order of an account's rules as plain values: moving a rule, and
/// following a drag.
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

    /// An order is given to other rules than it was asked for.
    func testApplying() {
        XCTAssertEqual(RuleOrder.applying([3, 1, 2], to: [1, 2, 3]), [3, 1, 2])
        XCTAssertEqual(RuleOrder.applying([3, 1, 2], to: [2, 3]), [3, 2], "one is gone")
        XCTAssertEqual(RuleOrder.applying([3, 2], to: [1, 2, 3]), [1, 3, 2], "the first one is new")
        XCTAssertEqual(RuleOrder.applying([3, 1], to: [1, 2, 3]), [3, 1, 2], "one after the first is new")
        XCTAssertEqual(RuleOrder.applying([2, 1], to: [1, 2, 3, 4]), [2, 1, 3, 4], "the last ones are new")
        XCTAssertEqual(RuleOrder.applying([3, 1], to: [1, 5, 6, 3]), [3, 1, 5, 6], "two in the middle are new")
        XCTAssertEqual(RuleOrder.applying([], to: [1, 2]), [1, 2])
        XCTAssertEqual(RuleOrder.applying([1, 2], to: []), [])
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
        XCTAssertEqual(OrderMove.allCases.map(\.title), ["Move Up", "Move Down"])
        XCTAssertEqual(OrderMove.allCases.map(\.step), [-1, 1])
    }
}
