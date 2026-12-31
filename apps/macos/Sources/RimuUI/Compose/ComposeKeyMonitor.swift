import AppKit

/// Keys a compose window handles itself, whatever has focus.
public enum ComposeKey: Equatable, Sendable {
    /// Esc: hide suggestions, else close the window (asking first when changed).
    case escape
    /// Up arrow: previous suggestion.
    case up
    /// Down arrow: next suggestion.
    case down
    /// Return: accept the highlighted suggestion, or finish the address typed.
    case accept
    /// Tab: accept the highlighted suggestion, or finish the address typed and move on.
    case tab
    /// Send: `⌘Return`, or `⇧⌘D` with the Apple Mail keys.
    case send
    /// `⌘.`: enter or leave Zen mode.
    case toggleZen
    /// `⌘P`: show or hide the preview.
    case togglePreview
    /// `⌥⌘E`: encrypt the message, or stop that (the lock).
    case toggleEncryption

    /// The compose key for a key press.
    ///
    /// - Parameters:
    ///   - keyCode: The hardware key code.
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifiers.
    ///   - preset: The shortcut preset in use (Gmail unless given).
    /// - Returns: The key, or `nil` for keys compose leaves alone.
    public static func from(
        keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, preset: KeymapPreset = .gmail
    ) -> ComposeKey? {
        let others: NSEvent.ModifierFlags = modifiers.intersection([.control, .option, .shift])
        let command: Bool = modifiers.contains(.command)
        switch preset {
        case .gmail, .outlook:
            break
        case .appleMail:
            if command, others == [.shift], characters?.lowercased() == "d" {
                return .send
            }
        }
        switch (keyCode, command) {
        case (36, true), (76, true):
            return others.isEmpty && sendsWithCommandReturn(preset) ? .send : nil
        case (36, false), (76, false):
            return others.isEmpty ? .accept : nil
        case (48, false):
            return others.isEmpty ? .tab : nil
        case (53, false):
            return others.isEmpty ? .escape : nil
        case (126, false):
            return .up
        case (125, false):
            return .down
        default:
            // Deliberate fallback: the keyboard is an open set; only the keys above are compose keys.
            if command, others == [.option], characters?.lowercased() == "e" {
                return .toggleEncryption
            }
            guard command, others.isEmpty else {
                return nil
            }
            switch characters?.lowercased() {
            case ".":
                return .toggleZen
            case "p":
                return .togglePreview
            default:
                return nil
            }
        }
    }
}

extension ComposeKey {
    /// Whether `⌘Return` sends in a preset.
    ///
    /// - Parameter preset: The preset.
    /// - Returns: `false` for the Apple Mail keys, where Send is `⇧⌘D`.
    static func sendsWithCommandReturn(_ preset: KeymapPreset) -> Bool {
        switch preset {
        case .gmail, .outlook: return true
        case .appleMail: return false
        }
    }

    /// The Send key cap in a preset.
    ///
    /// - Parameter preset: The preset.
    /// - Returns: "⌘ Enter", or "⇧⌘D" for the Apple Mail keys.
    public static func sendLabel(in preset: KeymapPreset) -> String {
        sendsWithCommandReturn(preset) ? "⌘ Enter" : KeyChord(key: "d", modifiers: [.shift, .command]).label
    }
}

/// Delivers compose keys of one window to a handler, even while typing; keys
/// the handler declines go on to the focused field as usual.
@MainActor
final class ComposeKeyMonitor {
    /// The compose window.
    weak var window: NSWindow? {
        didSet { held.window = window }
    }
    /// The shortcut preset in use.
    var preset: KeymapPreset = .gmail
    /// Called first for the keys of the recipients in an address field;
    /// returns whether it used the key.
    var recipientKey: (@MainActor (RecipientKeyPress) -> Bool)?
    /// Keeps the keys meant for an editor that a command is opening, this
    /// window's or another one, and types those for this one into its text.
    let held: HeldKeyDelivery = HeldKeyDelivery()
    /// The installed AppKit monitor, if any.
    private var monitor: Any?
    /// The installed mouse monitor, if any.
    private var mouseMonitor: Any?

    /// Start listening.
    ///
    /// - Parameter handler: Returns `true` when it handled the key.
    func start(handler: @escaping @MainActor (ComposeKey) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window else {
                    return false
                }
                if let isTaken: Bool = self?.held.keep(event) {
                    return isTaken
                }
                guard !InputMethodKeys.own(event, in: window) else {
                    return false
                }
                if let press: RecipientKeyPress = RecipientKeyPress.from(event, in: window),
                    self?.recipientKey?(press) == true
                {
                    return true
                }
                guard
                    let key = ComposeKey.from(
                        keyCode: event.keyCode,
                        characters: event.chordCharacters,
                        modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask),
                        preset: self?.preset ?? .gmail
                    )
                else {
                    return false
                }
                if ComposeKey.isRepeatedSend(key, isARepeat: event.isARepeat) {
                    // A held Send key: swallowed, never a second Send.
                    return true
                }
                return handler(key)
            }
            return handled ? nil : event
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event: NSEvent = event
            MainActor.assumeIsolated {
                if let window = self?.window, event.window === window {
                    self?.held.clicked()
                }
            }
            return event
        }
    }

    /// Stop listening.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
        mouseMonitor = nil
    }
}
