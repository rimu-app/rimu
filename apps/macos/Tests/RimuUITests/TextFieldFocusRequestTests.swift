import AppKit
import XCTest

@testable import RimuUI

/// The keyboard goes to a text field also when it was asked for before the field was on screen.
@MainActor
final class TextFieldFocusRequestTests: XCTestCase {
    /// Let the main queue's waiting work run.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(30))
    }

    /// The probe waits for its window, focuses once, and leaves the keyboard alone afterwards.
    func testWaitsForTheWindow() async throws {
        let window: NSWindow = KeyPresses.makeWindow()
        defer { window.close() }
        let bar: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
        let field: NSTextField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        let probe: TextFieldFocuser.ProbeView = TextFieldFocuser.ProbeView(frame: field.frame)
        bar.addSubview(field)
        bar.addSubview(probe)
        probe.focusField()
        try await settle()
        XCTAssertNil(field.currentEditor())

        window.contentView?.addSubview(bar)
        try await settle()
        XCTAssertNotNil(field.currentEditor())
        XCTAssertTrue(window.firstResponder === field.currentEditor())

        window.makeFirstResponder(nil)
        bar.removeFromSuperview()
        window.contentView?.addSubview(bar)
        try await settle()
        XCTAssertNil(field.currentEditor(), "a request is carried out once")
    }
}
