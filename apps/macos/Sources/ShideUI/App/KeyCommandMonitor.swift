import AppKit
import SwiftUI

/// Delivers single-key shortcuts to the window model wherever keyboard focus
/// is, as long as the user is not typing into a text field.
///
/// SwiftUI's `onKeyPress` only fires for the focused view, so a shortcut such
/// as `j` would do nothing after a click on the reading pane or the sidebar.
/// A keyboard-first client cannot have that, so key presses are read from the
/// application's event stream instead.
@MainActor
final class KeyCommandMonitor {
    /// The installed AppKit monitor, if any.
    private var monitor: Any?
    /// The window whose key presses are handled; other windows (compose) are left alone.
    weak var window: NSWindow?
    /// While this returns `true` (the command palette is open) keys are left alone.
    var isSuspended: (@MainActor () -> Bool)?

    /// Start listening.
    ///
    /// - Parameter perform: Called with each command a key press maps to.
    func start(perform: @escaping @MainActor (MailCommand) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard self?.isSuspended?() != true, let window = self?.window, event.window === window,
                    let command: MailCommand = KeyCommandMonitor.command(for: event)
                else {
                    return false
                }
                perform(command)
                return true
            }
            return handled ? nil : event
        }
    }

    /// Stop listening.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    /// The command a key press stands for, if it should be handled here.
    ///
    /// While a text field is being edited only Esc is taken, so typing is
    /// never hijacked.
    ///
    /// - Parameter event: The key-down event.
    /// - Returns: The command, or `nil` to let the event through.
    static func command(for event: NSEvent) -> MailCommand? {
        let modifiers: NSEvent.ModifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return command(
            characters: event.characters ?? "",
            modifiers: modifiers,
            isTyping: event.window?.firstResponder is NSTextView
        )
    }

    /// The command for a key press, as a pure decision (tested without events).
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced.
    ///   - modifiers: The device-independent modifier flags.
    ///   - isTyping: Whether a text view (field editor or editor) has focus.
    /// - Returns: The command, or `nil` to let the key through.
    static func command(characters: String, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> MailCommand? {
        let commandLike: Bool = !modifiers.isDisjoint(with: [.command, .control, .option])
        guard let command: MailCommand = KeyboardMap.command(characters: characters, hasCommandLikeModifier: commandLike)
        else {
            return nil
        }
        if isTyping && command != .clearSearch {
            return nil
        }
        return command
    }
}

/// Installs a [`KeyCommandMonitor`] for as long as a view is on screen.
struct KeyCommands: ViewModifier {
    /// Called with each command a key press maps to.
    let perform: @MainActor (MailCommand) -> Void
    /// While this returns `true`, shortcuts are off (the palette handles keys).
    var isSuspended: (@MainActor () -> Bool)?
    /// The monitor owned by this modifier.
    @State private var monitor: KeyCommandMonitor = KeyCommandMonitor()

    /// Attach the monitor's lifetime to the content.
    ///
    /// - Parameter content: The view to wrap.
    /// - Returns: The view, with shortcuts active while it is visible.
    func body(content: Content) -> some View {
        content
            .background(WindowReader { window in monitor.window = window })
            .onAppear {
                monitor.isSuspended = isSuspended
                monitor.start(perform: perform)
            }
            .onDisappear { monitor.stop() }
    }
}
