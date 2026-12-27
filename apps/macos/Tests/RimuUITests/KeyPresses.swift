import AppKit
import XCTest

/// Synthetic key presses sent through the application, as typed ones arrive.
@MainActor
enum KeyPresses {
    /// Turns the Mac's spelling correction off for the texts of this test
    /// run, once. Its bubble shows up a moment after a word was typed, also
    /// when the next test runs, and takes the next Esc of any window.
    private static let withoutCorrections: Void = {
        var arguments: [String: Any] = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["NSAutomaticSpellingCorrectionEnabled"] = false
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }()

    /// A window that takes keys, off the screen. Put its texts in after it was made.
    ///
    /// - Returns: The window.
    static func makeWindow() -> NSWindow {
        _ = withoutCorrections
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -3000, y: -3000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// Press a key in a window.
    ///
    /// - Parameters:
    ///   - characters: What the key types.
    ///   - keyCode: The hardware key code.
    ///   - modifiers: The modifiers held.
    ///   - isARepeat: Whether the press is the repeat of a held key.
    ///   - window: The window.
    static func press(
        _ characters: String, keyCode: Int, modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false, in window: NSWindow
    ) throws {
        let event: NSEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: isARepeat, keyCode: UInt16(keyCode)))
        NSApplication.shared.sendEvent(event)
    }

    /// Press a mouse button in a window.
    ///
    /// - Parameters:
    ///   - type: Which.
    ///   - window: The window.
    static func click(_ type: NSEvent.EventType = .leftMouseDown, in window: NSWindow) throws {
        NSApplication.shared.sendEvent(
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 150, y: 80), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1)))
    }
}
