import AppKit
import Carbon

/// Keeps what is pressed in a window for an editor that a command is opening
/// (`EditorsAhead`), and types it into that editor's text as soon as that has
/// the keyboard. Another text of the window, with the keyboard or not, gets none of it.
@MainActor
final class HeldKeyDelivery {
    /// The window.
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
    /// The editors to come.
    private weak var editors: EditorsAhead?
    /// Which window it is.
    private var source: (@MainActor () -> KeySource)?
    /// Whether nothing over the window has its keys.
    private var hasKeys: (@MainActor () -> Bool)?
    /// Whether no other window that shows mail is in front of it.
    private var isInFront: (@MainActor () -> Bool)?
    /// Whether it types kept keys now, which come by here again.
    private var isDelivering: Bool = false
    /// The first-responder observation of the window.
    private var observation: NSKeyValueObservation?

    /// Keep the keys that are meant for an editor to come.
    ///
    /// - Parameters:
    ///   - editors: The editors to come.
    ///   - source: Which window it is, now.
    ///   - hasKeys: Whether nothing over the window has its keys.
    ///   - isInFront: Whether no other window that shows mail is in front of it.
    func keepKeys(
        of editors: EditorsAhead, in source: @escaping @MainActor () -> KeySource,
        while hasKeys: @escaping @MainActor () -> Bool = { true },
        isInFront: @escaping @MainActor () -> Bool = { true }
    ) {
        self.editors = editors
        self.source = source
        self.hasKeys = hasKeys
        self.isInFront = isInFront
    }

    /// The draft whose text has the window's keyboard; `nil` for any other text, or none.
    private var focusedEditor: UUID? {
        guard let window, let text = window.firstResponder as? NSTextView, let source = source?() else {
            return nil
        }
        switch source {
        case .mail:
            return EditorMarkerView.editor(of: text, in: window)
        case .compose(let id):
            return id
        }
    }

    /// Keep a key if it is meant for an editor to come. Esc gives up waiting.
    /// While an input method composes in the text that still has the keyboard,
    /// the keys are its own: they finish or cancel what it offers there.
    /// A chord with Command or Control goes on to the menus, which leave the
    /// mail behind the editor alone; the window's own tab keys do nothing, nor
    /// does a chord that another text with the keyboard would take, such as Paste.
    ///
    /// - Parameter event: The key press.
    /// - Returns: Whether the key is dealt with; `nil` when it is the
    ///   window's, also when the editor has the keyboard by now.
    func keep(_ event: NSEvent) -> Bool? {
        guard !isDelivering, let editors, let source = source?(), hasKeys?() == true, editors.areExpected(from: source) else {
            return nil
        }
        if let window, InputMethodKeys.own(event, in: window) {
            return nil
        }
        if let focused = focusedEditor, focused == editors.expected(from: source)?.editor {
            deliver()
            // Nothing waits any more, unless its window is not in front yet or a Tab was typed.
            guard editors.expected(from: source)?.editor == focused else {
                return nil
            }
        }
        let modifiers: NSEvent.ModifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == UInt16(kVK_Escape), modifiers.isDisjoint(with: [.command, .control, .option, .shift]) {
            editors.giveUp()
            return true
        }
        guard modifiers.isDisjoint(with: [.command, .control]) else {
            return isTaken(event.chordCharacters, modifiers: modifiers, by: source)
        }
        editors.hold(HeldKey(event), from: source)
        return true
    }

    /// Whether a chord must not go on while an editor is to come.
    ///
    /// - Parameters:
    ///   - characters: Its characters.
    ///   - modifiers: Its modifiers.
    ///   - source: The window.
    /// - Returns: `true` for the tab keys of a window that shows mail, and
    ///   for all but a few of the app's own while a text has the keyboard.
    private func isTaken(_ characters: String, modifiers: NSEvent.ModifierFlags, by source: KeySource) -> Bool {
        switch source {
        case .mail:
            if KeyCommandMonitor.tabKey(characters: characters, modifiers: modifiers) != nil {
                return true
            }
        case .compose:
            break
        }
        let isOfTheApp: Bool = !modifiers.contains(.control) && ["n", "q", "h", "m", ",", "`"].contains(characters.lowercased())
        return window?.firstResponder is NSTextView && !isOfTheApp
    }

    /// A mouse button was pressed in the window: the keys are for what was clicked.
    func clicked() {
        editors?.giveUp()
    }

    /// Type the keys on the next turn of the run loop: what gives a text the
    /// keyboard sets its cursor right after that.
    func deliverSoon() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.deliver() }
        }
    }

    /// Type the keys now, if their editor has the keyboard. They go through the
    /// application as real ones, so the editor's own keys work as
    /// well; a window that is not the key window gets them itself, as the
    /// application would drop them. After a Tab the rest waits until the
    /// keyboard is where that puts it.
    private func deliver() {
        guard !isDelivering, hasKeys?() == true, isInFront?() == true, let window, let editors, let source = source?(),
            let editor = focusedEditor
        else {
            return
        }
        isDelivering = true
        defer { isDelivering = false }
        while focusedEditor == editor, let key = editors.takeNext(for: editor, in: source) {
            guard let event = key.event(in: window) else {
                continue
            }
            if window.isKeyWindow {
                NSApplication.shared.sendEvent(event)
            } else {
                window.sendEvent(event)
            }
            if key.keyCode == UInt16(kVK_Tab), editors.hasTyped(for: editor) {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
                    MainActor.assumeIsolated { self?.deliver() }
                }
                return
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
