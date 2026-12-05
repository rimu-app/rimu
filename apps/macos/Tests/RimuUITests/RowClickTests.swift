import AppKit
import XCTest

@testable import RimuUI

/// What a click on a message list row does, by its modifiers and click count.
final class RowClickTests: XCTestCase {
    /// A plain click shows the row in the reading pane.
    func testPlainClickActivates() {
        XCTAssertEqual(RowClick.action(clickCount: 1, modifiers: []), .activate)
    }

    /// The second click of a double-click opens the conversation in its own window.
    func testDoubleClickOpensAWindow() {
        XCTAssertEqual(RowClick.action(clickCount: 2, modifiers: []), .openInWindow)
        XCTAssertEqual(RowClick.action(clickCount: 3, modifiers: []), .openInWindow)
    }

    /// Option-click opens a tab, whatever the click count.
    func testOptionClickOpensATab() {
        XCTAssertEqual(RowClick.action(clickCount: 1, modifiers: [.option]), .openInTab)
        XCTAssertEqual(RowClick.action(clickCount: 2, modifiers: [.option]), .openInTab)
    }

    /// Cmd-click and Shift-click keep selecting, also when clicked quickly twice.
    func testSelectionClicksAreUnchanged() {
        XCTAssertEqual(RowClick.action(clickCount: 1, modifiers: [.command]), .toggleSelection)
        XCTAssertEqual(RowClick.action(clickCount: 2, modifiers: [.command]), .toggleSelection)
        XCTAssertEqual(RowClick.action(clickCount: 1, modifiers: [.shift]), .selectRange)
        XCTAssertEqual(RowClick.action(clickCount: 2, modifiers: [.shift]), .selectRange)
        XCTAssertEqual(RowClick.action(clickCount: 1, modifiers: [.command, .option]), .toggleSelection)
    }

    /// Caps Lock and the like do not change the meaning of a click.
    func testOtherFlagsAreIgnored() {
        XCTAssertEqual(RowClick.action(clickCount: 1, modifiers: [.capsLock]), .activate)
        XCTAssertEqual(RowClick.action(clickCount: 2, modifiers: [.capsLock, .numericPad]), .openInWindow)
    }
}
