import AppKit

/// Types what was pressed for an editor before it was there (`EditorsAhead`),
/// as soon as a text of its window has the keyboard.
@MainActor
final class HeldKeyDelivery {
    /// The window of the editor.
    weak var window: NSWindow? {
        didSet {
            guard window !== oldValue else {
                return
            }
            observation = window?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                // Key-value notifications for the first responder arrive on the main thread.
                MainActor.assumeIsolated { self?.deliverSoon() }
            }
        }
    }
    /// Whether the text with the keyboard is the editor's; every text of the window counts while unset.
    var isInEditor: (@MainActor () -> Bool)?
    /// Hands over what was typed, once.
    var take: (@MainActor () -> [HeldKey])?
    /// The first-responder observation of the window.
    private var observation: NSKeyValueObservation?

    /// Whether the editor has the keyboard.
    var hasKeyboard: Bool {
        window?.firstResponder is NSTextView && isInEditor?() ?? true
    }

    /// Type the keys on the next turn of the run loop: what gives a text the
    /// keyboard sets its cursor right after that.
    func deliverSoon() {
        guard hasKeyboard else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.deliver() }
        }
    }

    /// Type the keys now, if the editor has the keyboard. They go through the
    /// application as real ones, so Esc and the editor's other keys work as
    /// well; a window that is not the key window gets them itself, as the
    /// application would drop them.
    func deliver() {
        guard hasKeyboard, let window, let keys = take?() else {
            return
        }
        for key in keys {
            guard let event = key.event(in: window) else {
                continue
            }
            if window.isKeyWindow {
                NSApplication.shared.sendEvent(event)
            } else {
                window.sendEvent(event)
            }
        }
    }
}

extension HeldKey {
    /// Take a key press down.
    ///
    /// - Parameter event: The key-down event.
    @MainActor
    init(_ event: NSEvent) {
        self.init(
            characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            keyCode: event.keyCode, modifiers: event.modifierFlags.rawValue, isARepeat: event.isARepeat)
    }

    /// The press again, in a window.
    ///
    /// - Parameter window: The window.
    /// - Returns: The event.
    @MainActor
    func event(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: modifiers),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: charactersIgnoringModifiers, isARepeat: isARepeat,
            keyCode: keyCode)
    }
}
