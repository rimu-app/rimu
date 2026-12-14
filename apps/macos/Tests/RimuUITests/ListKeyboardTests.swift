import AppKit
import XCTest

@testable import RimuUI

/// When the list counts as having the keyboard, which decides the current
/// row's 2 pt ring: whenever its window's keys reach the list (`j`, `k`, the
/// arrows), not only after a click on a row.
@MainActor
final class ListKeyboardTests: XCTestCase {
    /// The list has the keyboard in the key window unless a text field is being edited.
    func testListTakesKeysForEveryCase() {
        XCTAssertTrue(RowLook.listTakesKeys(isKeyWindow: true, isTyping: false))
        XCTAssertFalse(RowLook.listTakesKeys(isKeyWindow: true, isTyping: true))
        XCTAssertFalse(RowLook.listTakesKeys(isKeyWindow: false, isTyping: false))
        XCTAssertFalse(RowLook.listTakesKeys(isKeyWindow: false, isTyping: true))
    }

    /// Typing is a text view as first responder (a field's editor), as the key monitor decides it.
    func testTypingIsATextViewAsFirstResponder() {
        XCTAssertFalse(ListKeyboardObserver.isTyping(nil))
        XCTAssertFalse(ListKeyboardObserver.isTyping(NSView()))
        XCTAssertTrue(ListKeyboardObserver.isTyping(NSTextView()))
    }

    /// A fresh model's list has no keyboard until its window says so.
    func testTheModelStartsWithoutTheKeyboard() {
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }))
        XCTAssertFalse(model.listHasKeyboard)
        model.listKeyboardChanged(true)
        XCTAssertTrue(model.listHasKeyboard)
        model.listKeyboardChanged(false)
        XCTAssertFalse(model.listHasKeyboard)
    }

    /// The observer reports the list's keyboard at once, loses it while a
    /// field of the window is edited and gets it back when editing ends,
    /// with no click on the list in between.
    func testTheObserverFollowsTheFirstResponder() {
        _ = NSApplication.shared
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field: NSTextField = NSTextField(frame: NSRect(x: 10, y: 10, width: 120, height: 22))
        window.contentView?.addSubview(field)
        window.makeFirstResponder(nil)

        var reported: [Bool] = []
        let observer: ListKeyboardObserver = ListKeyboardObserver()
        // A test run has no key window: the window counts as key here.
        observer.isKeyWindow = { _ in true }
        observer.attach(to: window) { reported.append($0) }
        settle()
        XCTAssertEqual(reported, [true], "the list has the keyboard as soon as the window is known")

        XCTAssertTrue(window.makeFirstResponder(field))
        settle()
        XCTAssertEqual(reported, [true, false], "editing a field takes it")

        window.makeFirstResponder(nil)
        settle()
        XCTAssertEqual(reported, [true, false, true], "ending the edit gives it back")

        observer.isKeyWindow = { _ in false }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        settle()
        XCTAssertEqual(reported, [true, false, true, false], "another window being key takes it")

        observer.attach(to: nil) { reported.append($0) }
        window.makeFirstResponder(field)
        settle()
        XCTAssertEqual(reported, [true, false, true, false], "a detached observer reports nothing")
    }

    /// Let the observer's deferred report run.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
}
