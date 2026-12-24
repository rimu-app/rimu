import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// The keys of a mail window and of a compose window, from key presses sent
/// through the application.
@MainActor
final class KeyCommandMonitorTests: XCTestCase {
    /// The window keys are pressed in.
    private var window: NSWindow = NSWindow()
    /// The monitor of a mail window.
    private var monitor: KeyCommandMonitor = KeyCommandMonitor()
    /// The commands it gave.
    private var commands: [MailCommand] = []
    /// The tab keys it gave.
    private var tabKeys: [TabKey] = []

    /// A mail window with its monitor.
    override func setUp() async throws {
        window = KeyPresses.makeWindow()
        monitor = KeyCommandMonitor()
        commands = []
        tabKeys = []
        monitor.window = window
        monitor.start(
            perform: { [weak self] in self?.commands.append($0) }, leaveSearch: {}, searchKey: { _ in false },
            tabKey: { [weak self] key in
                self?.tabKeys.append(key)
                return true
            },
            threadKey: { _ in false })
    }

    /// Stop the monitor.
    override func tearDown() async throws {
        monitor.stop()
        window.close()
    }

    /// With a Russian layout the keys act by position, `g i` and the keys with Command too.
    func testRussianLetters() throws {
        try KeyPresses.press("о", keyCode: kVK_ANSI_J, in: window)
        try KeyPresses.press("у", keyCode: kVK_ANSI_E, in: window)
        try KeyPresses.press("п", keyCode: kVK_ANSI_G, in: window)
        try KeyPresses.press("ш", keyCode: kVK_ANSI_I, in: window)
        try KeyPresses.press("ф", keyCode: kVK_ANSI_A, modifiers: .command, in: window)
        try KeyPresses.press("ц", keyCode: kVK_ANSI_W, modifiers: .command, in: window)
        XCTAssertEqual(commands, [.next, .archive, .goToInbox, .selectAll])
        XCTAssertEqual(tabKeys, [.close])
    }

    /// The chords of a preset act by position too.
    func testRussianLettersInAPreset() throws {
        monitor.preset = { .outlook }
        try KeyPresses.press("у", keyCode: kVK_ANSI_E, modifiers: .control, in: window)
        try KeyPresses.press("ъ", keyCode: kVK_ANSI_RightBracket, modifiers: .control, in: window)
        XCTAssertEqual(commands, [.archive, .next])
    }

    /// Letters typed into a text are never taken, in any script.
    func testTypingIsLeftAlone() throws {
        let text: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
        window.contentView?.addSubview(text)
        window.makeFirstResponder(text)
        for (characters, keyCode) in [("у", kVK_ANSI_E), ("о", kVK_ANSI_J), ("e", kVK_ANSI_E), ("№", kVK_ANSI_3)] {
            try KeyPresses.press(characters, keyCode: keyCode, in: window)
        }
        XCTAssertEqual(commands, [])
    }

    /// The compose keys with a letter act by position.
    func testComposeKeysWithRussianLetters() throws {
        let compose: ComposeKeyMonitor = ComposeKeyMonitor()
        let composeWindow: NSWindow = KeyPresses.makeWindow()
        defer {
            compose.stop()
            composeWindow.close()
        }
        var keys: [ComposeKey] = []
        compose.window = composeWindow
        compose.preset = .appleMail
        compose.start { key in
            keys.append(key)
            return true
        }
        try KeyPresses.press("з", keyCode: kVK_ANSI_P, modifiers: .command, in: composeWindow)
        try KeyPresses.press("ю", keyCode: kVK_ANSI_Period, modifiers: .command, in: composeWindow)
        try KeyPresses.press("В", keyCode: kVK_ANSI_D, modifiers: [.command, .shift], in: composeWindow)
        XCTAssertEqual(keys, [.togglePreview, .toggleZen, .send])
    }

    /// `z` in Settings undoes by position.
    func testSettingsUndoWithARussianLetter() throws {
        let undoKey: SettingsUndoKeyMonitor = SettingsUndoKeyMonitor()
        defer { undoKey.stop() }
        let settings: NSWindow = KeyPresses.makeWindow()
        defer { settings.close() }
        var undone: Int = 0
        undoKey.window = settings
        undoKey.start {
            undone += 1
            return true
        }
        try KeyPresses.press("я", keyCode: kVK_ANSI_Z, in: settings)
        XCTAssertEqual(undone, 1)
    }
}
