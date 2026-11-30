import AppKit
import XCTest

@testable import ShideUI

/// The focus and caret probes find their own text field, not the first one
/// in the window (the search field answered for the quick reply's address
/// input and opened the search hint panel).
@MainActor
final class TextFieldProbeTests: XCTestCase {
    /// Among sibling text fields, a probe over the second finds the second.
    func testProbeFindsTheFieldItStandsOn() {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        let root: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = root
        let search: NSTextField = NSTextField(frame: NSRect(x: 200, y: 360, width: 300, height: 22))
        let address: NSTextField = NSTextField(frame: NSRect(x: 100, y: 100, width: 120, height: 18))
        let probe: NSView = NSView(frame: address.frame)
        let searchProbe: NSView = NSView(frame: search.frame)
        for view: NSView in [search, address, probe, searchProbe] {
            root.addSubview(view)
        }
        XCTAssertTrue(TextFieldFocuser.nearestTextField(to: probe) === address)
        XCTAssertTrue(TextFieldFocuser.nearestTextField(to: searchProbe) === search)
    }

    /// The frame containing the point wins; otherwise the nearest one.
    func testClosestFrame() {
        let frames: [CGRect] = [CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 100, y: 0, width: 10, height: 10)]
        XCTAssertEqual(TextFieldFocuser.closest(to: CGPoint(x: 105, y: 5), among: frames), 1)
        XCTAssertEqual(TextFieldFocuser.closest(to: CGPoint(x: 30, y: 5), among: frames), 0)
        XCTAssertNil(TextFieldFocuser.closest(to: .zero, among: []))
    }
}
