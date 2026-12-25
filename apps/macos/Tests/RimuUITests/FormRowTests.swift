import SwiftUI
import XCTest

@testable import RimuUI

/// The settings form's row: its label and its spaces.
@MainActor
final class FormRowTests: XCTestCase {
    /// A label ends in a colon; a row that continues a group has none.
    func testLabelEndsInAColon() {
        XCTAssertEqual(FormRow<EmptyView>.label("Undo send"), "Undo send:")
        XCTAssertEqual(FormRow<EmptyView>.label(""), "")
    }

    /// The label column is 150 wide, 12 before the controls.
    func testColumn() {
        XCTAssertEqual(TextScale.scaled(150, by: 1), 150)
        XCTAssertEqual(FormRow<EmptyView>.gap, 12)
    }

    /// A General row is 36 high: a 30 pt pop-up has 3 above and below and
    /// the label 6 lower; an 18 pt checkbox title has 9 above and the
    /// label level with it.
    func testCompactRow() {
        let popUp: FormRowInsets = FormRowInsets(style: .compact, controlHeight: 30, line: 18, rowHeight: 36)
        XCTAssertEqual(popUp, FormRowInsets(top: 3, bottom: 3, label: 6, minHeight: 36))
        XCTAssertEqual(popUp.top + 30 + popUp.bottom, 36)
        let checkbox: FormRowInsets = FormRowInsets(style: .compact, controlHeight: 18, line: 18, rowHeight: 36)
        XCTAssertEqual(checkbox, FormRowInsets(top: 9, bottom: 3, label: 0, minHeight: 36))
    }

    /// A Reading row has 4 above and below its control: 38 for a pop-up,
    /// 44 for a checkbox with a caption 4 under it.
    func testPaddedRow() {
        let popUp: FormRowInsets = FormRowInsets(style: .padded, controlHeight: 30, line: 18, rowHeight: 36)
        XCTAssertEqual(popUp, FormRowInsets(top: 4, bottom: 4, label: 6, minHeight: nil))
        let checkbox: FormRowInsets = FormRowInsets(style: .padded, controlHeight: 18, line: 18, rowHeight: 36)
        XCTAssertEqual(checkbox.label, 0)
        XCTAssertEqual(checkbox.top + 18 + 4 + 14 + checkbox.bottom, 44)
    }

    /// At a larger text size the label still sits on the control's first line.
    func testScaledRow() {
        let large: FormRowInsets = FormRowInsets(style: .compact, controlHeight: 34.5, line: 20.5, rowHeight: 41.5)
        XCTAssertEqual(large.label, 7)
        XCTAssertEqual(large.top, 3.5)
        XCTAssertEqual(large.minHeight, 41.5)
    }
}
