import AppKit
import SwiftUI
import XCTest

@testable import KitteUI

/// The search field's idle and focused looks (Figma "Search" 5:78) and how
/// real keyboard focus is detected.
@MainActor
final class SearchFieldStyleTests: XCTestCase {
    /// Idle: bg/inset, no stroke or ring, the "/" keycap.
    func testIdleLook() {
        let style: SearchFieldStyle = SearchFieldStyle(isFocused: false)
        XCTAssertEqual(style.fill, Palette.inset)
        XCTAssertNil(style.stroke)
        XCTAssertNil(style.ring)
        XCTAssertEqual(style.keycap, "/")
    }

    /// Focused: bg/surface, a 2 pt inside accent stroke, a 3 pt ring of accent
    /// at 30 % on radius 11, and the "esc" keycap.
    func testFocusedLook() {
        let style: SearchFieldStyle = SearchFieldStyle(isFocused: true)
        XCTAssertEqual(style.fill, Palette.surface)
        XCTAssertEqual(style.stroke, SearchFieldStyle.Stroke(color: Palette.accent, width: 2))
        XCTAssertEqual(style.ring, SearchFieldStyle.Ring(color: Palette.accent.opacity(0.3), width: 3))
        XCTAssertEqual(style.keycap, "esc")
        XCTAssertEqual(SearchFieldStyle.cornerRadius, 8)
        XCTAssertEqual(SearchFieldStyle.ringCornerRadius, 11)
    }

    /// A field counts as focused while it, or the field editor working for it,
    /// is the first responder; another field's editor or another view does not.
    func testFocusFollowsFirstResponder() {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let field: NSTextField = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let other: NSTextField = NSTextField(frame: NSRect(x: 0, y: 40, width: 100, height: 22))
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(TextFieldFocusObserver.isEditing(field, firstResponder: window.firstResponder))
        XCTAssertFalse(TextFieldFocusObserver.isEditing(other, firstResponder: window.firstResponder))
        XCTAssertTrue(window.makeFirstResponder(other))
        XCTAssertFalse(TextFieldFocusObserver.isEditing(field, firstResponder: window.firstResponder))
        XCTAssertTrue(TextFieldFocusObserver.isEditing(field, firstResponder: field))
        XCTAssertFalse(TextFieldFocusObserver.isEditing(field, firstResponder: NSView()))
        XCTAssertFalse(TextFieldFocusObserver.isEditing(field, firstResponder: nil))
        XCTAssertFalse(TextFieldFocusObserver.isEditing(nil, firstResponder: window.firstResponder))
        window.makeFirstResponder(nil)
        XCTAssertFalse(TextFieldFocusObserver.isEditing(other, firstResponder: window.firstResponder))
    }
}
