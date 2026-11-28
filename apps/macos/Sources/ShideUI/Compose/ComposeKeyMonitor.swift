import AppKit

/// Esc closes a compose window, even while typing (the close guard asks first
/// when there are changes). Only key presses of its own window are taken.
@MainActor
final class ComposeKeyMonitor {
    /// The compose window.
    weak var window: NSWindow?
    /// The installed AppKit monitor, if any.
    private var monitor: Any?

    /// Start listening.
    func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window, Self.isPlainEscape(event) else {
                    return false
                }
                window.performClose(nil)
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

    /// Whether an event is Esc without modifiers.
    ///
    /// - Parameter event: The key-down event.
    /// - Returns: `true` for a plain Esc.
    static func isPlainEscape(_ event: NSEvent) -> Bool {
        let modifiers: NSEvent.ModifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.characters == KeyboardMap.escape && modifiers.isDisjoint(with: [.command, .control, .option, .shift])
    }
}
