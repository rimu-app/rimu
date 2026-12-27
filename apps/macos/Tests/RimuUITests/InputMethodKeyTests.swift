import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// The keys of an input method that is composing (Esc, Return, Tab and the
/// arrows) are its own: neither a mail window nor a compose window acts on them.
@MainActor
final class InputMethodKeyTests: XCTestCase {
    /// The keys an input method uses while it composes.
    private static let keys: [(characters: String, keyCode: Int)] = [
        ("\u{1B}", kVK_Escape), ("\r", kVK_Return), ("\t", kVK_Tab), ("\u{F700}", kVK_UpArrow), ("\u{F701}", kVK_DownArrow),
    ]

    /// The window keys are pressed in.
    private var window: NSWindow = NSWindow()
    /// Its text, which has the keyboard.
    private var text: NSTextView = NSTextView()

    /// A window whose text has the keyboard.
    override func setUp() async throws {
        window = KeyPresses.makeWindow()
        text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
        window.contentView?.addSubview(text)
        window.makeFirstResponder(text)
    }

    /// Close the window.
    override func tearDown() async throws {
        window.close()
    }

    /// Start composing in the text.
    private func compose() {
        text.setMarkedText(
            "ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Press each of the input method's keys, composing anew before each.
    private func pressKeys() throws {
        for (characters, keyCode) in Self.keys {
            compose()
            XCTAssertTrue(text.hasMarkedText())
            try KeyPresses.press(characters, keyCode: keyCode, in: window)
        }
    }

    /// Esc that ends a composition does not close a compose window.
    func testComposeWindowLeavesThemAlone() throws {
        let monitor: ComposeKeyMonitor = ComposeKeyMonitor()
        defer { monitor.stop() }
        var keys: [ComposeKey] = []
        monitor.window = window
        monitor.start { key in
            keys.append(key)
            return true
        }
        try pressKeys()
        XCTAssertEqual(keys, [])

        text.unmarkText()
        try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: window)
        XCTAssertEqual(keys, [.escape], "without a composition Esc is the window's again")
    }

    /// Keys with Command still work while an input method composes.
    func testCommandKeysStillWork() throws {
        let monitor: ComposeKeyMonitor = ComposeKeyMonitor()
        defer { monitor.stop() }
        var keys: [ComposeKey] = []
        monitor.window = window
        monitor.start { key in
            keys.append(key)
            return true
        }
        compose()
        try KeyPresses.press("\r", keyCode: kVK_Return, modifiers: .command, in: window)
        XCTAssertEqual(keys, [.send])
    }

    /// Esc that ends a composition does not close the quick reply, and the
    /// search and find fields do not act on the input method's keys either.
    func testMailWindowLeavesThemAlone() throws {
        let monitor: KeyCommandMonitor = KeyCommandMonitor()
        defer { monitor.stop() }
        var used: [String] = []
        monitor.window = window
        monitor.start(
            perform: { used.append("\($0)") }, leaveSearch: { used.append("leaveSearch") },
            searchKey: { key in
                used.append("search \(key)")
                return true
            },
            tabKey: { _ in false }, threadKey: { _ in false })
        monitor.quickReplyKey = { key in
            used.append("reply \(key)")
            return true
        }
        monitor.findKey = { key in
            used.append("find \(key)")
            return true
        }
        for owner in ["reply", "find", "search"] {
            monitor.quickReplyOwnsTyping = { owner == "reply" }
            monitor.findOwnsTyping = { owner == "find" }
            try pressKeys()
            XCTAssertEqual(used, [], owner)
        }

        text.unmarkText()
        monitor.quickReplyOwnsTyping = { true }
        monitor.findOwnsTyping = { false }
        try KeyPresses.press("\u{1B}", keyCode: kVK_Escape, in: window)
        XCTAssertEqual(used, ["reply compose(RimuUI.ComposeKey.escape)"])
    }
}
