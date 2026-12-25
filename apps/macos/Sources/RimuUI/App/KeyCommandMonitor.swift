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
    /// The installed mouse monitor, if any.
    private var mouseMonitor: Any?
    /// The window whose key presses are handled; other windows (compose) are left alone.
    weak var window: NSWindow? {
        didSet { delivery.window = window }
    }
    /// While this returns `true` (the command palette is open) keys are left alone.
    var isSuspended: (@MainActor () -> Bool)?
    /// Whether the keys are meant for an editor that a command is opening.
    var keepsKeys: (@MainActor () -> Bool)?
    /// Called with each key while they are.
    var keepKey: (@MainActor (HeldKey) -> Void)?
    /// Called when the reply box has the keyboard; returns what was typed for it before.
    var boxTookKeyboard: (@MainActor () -> [HeldKey])?
    /// Called for a mouse button pressed anywhere in the window.
    var clicked: (@MainActor () -> Void)?
    /// Types the kept keys into the reply box.
    private let delivery: HeldKeyDelivery = HeldKeyDelivery()
    /// Whether the open quick-reply box takes typing keys (it is open and the
    /// search field does not have the keyboard).
    var quickReplyOwnsTyping: (@MainActor () -> Bool)?
    /// Called for the box's keys while one of its fields is edited; returns
    /// whether it used the key (otherwise the field gets it).
    var quickReplyKey: (@MainActor (QuickReplyKey) -> Bool)?
    /// Whether the find field is being edited.
    var findOwnsTyping: (@MainActor () -> Bool)?
    /// Called for the find field's keys while it is edited; returns whether it used the key.
    var findKey: (@MainActor (FindKey) -> Bool)?
    /// The shortcut preset in use (Gmail when unset).
    var preset: (@MainActor () -> KeymapPreset)?
    /// Whether Up and Down (with or without Shift) move through the message
    /// list now: the window shows one. Unset in a window without a list.
    var listArrows: (@MainActor () -> Bool)?
    /// The pending `g` of a "Go to Inbox" sequence.
    private var sequence: KeySequence = KeySequence()
    /// The characters AppKit reports for Arrow Down (`NSDownArrowFunctionKey`).
    static let downArrow: String = "\u{F701}"
    /// The characters AppKit reports for Arrow Up (`NSUpArrowFunctionKey`).
    static let upArrow: String = "\u{F700}"

    /// Start listening.
    ///
    /// - Parameters:
    ///   - perform: Called with each command a key press maps to; for the
    ///     repeats of a held key only when the command goes on then
    ///     (`MailCommand.repeatsWhileHeld`).
    ///   - leaveSearch: Called for Arrow Down while the search field is being
    ///     edited (the only text field of the main window outside the palette).
    ///   - searchKey: Called first for Up, Down, Return, Tab and Esc while the
    ///     search field is edited (the hint panel); returns whether it used the key.
    ///   - tabKey: Called for Cmd+1…9 and Cmd+W; returns whether it used the key.
    ///   - threadKey: Called for Right and Left (expand, collapse the selected
    ///     conversation); returns whether it used the key.
    ///   - resultInTab: Called for Cmd+Return (open the selected search
    ///     result in a tab); returns whether it used the key.
    func start(
        perform: @escaping @MainActor (MailCommand) -> Void,
        leaveSearch: @escaping @MainActor () -> Void,
        searchKey: @escaping @MainActor (SearchHintPanel.Key) -> Bool,
        tabKey: @escaping @MainActor (TabKey) -> Bool,
        threadKey: @escaping @MainActor (ThreadKey) -> Bool,
        resultInTab: @escaping @MainActor () -> Bool = { false }
    ) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window else {
                    return false
                }
                if let isTaken: Bool = self?.keep(event) {
                    return isTaken
                }
                guard self?.isSuspended?() != true else {
                    return false
                }
                let modifiers: NSEvent.ModifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let preset: KeymapPreset = self?.preset?() ?? .gmail
                // A held key that changes mail acts once; its repeats are taken and do nothing.
                let run: @MainActor (MailCommand) -> Void = { command in
                    if !event.isARepeat || command.repeatsWhileHeld {
                        perform(command)
                    }
                }
                // By the key's position under a layout without Latin letters.
                let chordCharacters: String = event.chordCharacters
                if let key: TabKey = KeyCommandMonitor.tabKey(characters: chordCharacters, modifiers: modifiers) {
                    return tabKey(key)
                }
                if window.firstResponder is NSTextView, self?.findOwnsTyping?() == true {
                    // Typing in the find field: its own keys; never the search's, whose Down opens a result.
                    guard let key: FindKey = FindKey.from(characters: event.characters ?? "", modifiers: modifiers) else {
                        return false
                    }
                    return self?.findKey?(key) ?? false
                }
                if window.firstResponder is NSTextView, self?.quickReplyOwnsTyping?() == true {
                    // Typing in the quick-reply box: only its own keys, never the search's or the list's.
                    guard let key: QuickReplyKey = QuickReplyKey.from(
                        keyCode: event.keyCode, characters: chordCharacters, modifiers: modifiers,
                        preset: preset)
                    else {
                        return false
                    }
                    if case .compose(let composeKey) = key, ComposeKey.isRepeatedSend(composeKey, isARepeat: event.isARepeat) {
                        // A held Send key: swallowed, never a second Send.
                        return true
                    }
                    return self?.quickReplyKey?(key) ?? false
                }
                if KeyCommandMonitor.opensResultInTab(characters: event.characters ?? "", modifiers: modifiers), resultInTab() {
                    return true
                }
                if let key: SearchHintPanel.Key = KeyCommandMonitor.searchPanelKey(
                    characters: event.characters ?? "", modifiers: modifiers, isTyping: window.firstResponder is NSTextView),
                    searchKey(key)
                {
                    return true
                }
                if KeyCommandMonitor.leavesSearch(
                    characters: event.characters ?? "", modifiers: modifiers, isTyping: window.firstResponder is NSTextView)
                {
                    leaveSearch()
                    return true
                }
                if let key: ThreadKey = KeyCommandMonitor.threadKey(
                    characters: event.characters ?? "", modifiers: modifiers,
                    isTyping: KeyCommandMonitor.ownsArrows(window.firstResponder))
                {
                    return threadKey(key)
                }
                if self?.listArrows?() == true,
                    let command: MailCommand = KeyCommandMonitor.listArrowCommand(
                        characters: chordCharacters, modifiers: modifiers,
                        ownsArrows: KeyCommandMonitor.ownsArrows(window.firstResponder))
                {
                    // Wherever the keyboard is in the window (the list, the reading pane, nowhere), like `j` and `k`.
                    run(command)
                    return true
                }
                let typing: Bool = window.firstResponder is NSTextView
                if KeyCommandMonitor.selectsAll(characters: chordCharacters, modifiers: modifiers, isTyping: typing) {
                    run(.selectAll)
                    return true
                }
                if let command: MailCommand = Keymap.windowCommand(
                    characters: chordCharacters, flags: modifiers, isTyping: typing, preset: preset)
                {
                    // A chord of the preset (and Esc with the Apple Mail and Outlook keys).
                    run(command)
                    return true
                }
                switch preset {
                case .gmail:
                    break
                case .appleMail, .outlook:
                    // No single keys and no sequence.
                    return false
                }
                if typing {
                    guard let command: MailCommand = KeyCommandMonitor.command(for: event) else {
                        return false
                    }
                    run(command)
                    return true
                }
                let commandLike: Bool = !modifiers.isDisjoint(with: [.command, .control, .option])
                guard let monitor = self else {
                    return false
                }
                switch monitor.sequence.resolve(characters: event.singleKeyCharacters, hasCommandLikeModifier: commandLike, now: Date()) {
                case .command(let command):
                    run(command)
                    return true
                case .pending:
                    return true
                case .passThrough:
                    return false
                }
            }
            return handled ? nil : event
        }
        startMouseMonitor()
        delivery.isInEditor = { [weak self] in self?.quickReplyOwnsTyping?() ?? false }
        delivery.take = { [weak self] in
            // Another key's turn may come first: then nothing is kept any more.
            self?.keepsKeys?() == true ? self?.boxTookKeyboard?() ?? [] : []
        }
    }

    /// Keep the keys pressed while a command opens an editor for that.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - messageWindow: The message window the keys are read in; `nil` for the main window.
    func keepKeys(of model: AppModel, inMessageWindow messageWindow: UUID?) {
        keepsKeys = { [weak model] in model?.keepsKeys(ofMessageWindow: messageWindow) ?? false }
        keepKey = { [weak model] in model?.editors.hold($0, in: messageWindow) }
        boxTookKeyboard = { [weak model] in model?.editors.boxTookKeyboard(in: messageWindow) ?? [] }
        clicked = { [weak model] in model?.editors.giveUp() }
    }

    /// Keep a key for the editor that a command is opening, if one is. A
    /// chord with Command or Control goes on to the menus, which leave the
    /// mail behind the editor alone; the window's own tab keys do nothing.
    ///
    /// - Parameter event: The key press.
    /// - Returns: Whether the key is dealt with; `nil` when it is the
    ///   window's, also when the reply box has the keyboard by now.
    private func keep(_ event: NSEvent) -> Bool? {
        guard keepsKeys?() == true else {
            return nil
        }
        if delivery.hasKeyboard {
            delivery.deliver()
            return nil
        }
        let modifiers: NSEvent.ModifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control]) else {
            return Self.tabKey(characters: event.chordCharacters, modifiers: modifiers) != nil
        }
        keepKey?(HeldKey(event))
        return true
    }

    /// Start watching clicks, so a text field gives up the keyboard when the
    /// user clicks elsewhere in the window, and an editor to come the keys.
    ///
    /// Nothing else in the main window takes keyboard focus, so without this
    /// the search field would keep it invisibly after a click on the list,
    /// and single-key shortcuts (including `/`) would be typed into it.
    private func startMouseMonitor() {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event: NSEvent = event
            MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window else {
                    return
                }
                self?.clicked?()
                guard event.type == .leftMouseDown else {
                    return
                }
                let target: NSView? = window.contentView?.superview?.hitTest(event.locationInWindow)
                let onTextInput: Bool = KeyCommandMonitor.isTextInput(target)
                if KeyCommandMonitor.shouldEndEditing(isEditing: window.firstResponder is NSTextView, clickedTextInput: onTextInput) {
                    window.makeFirstResponder(nil)
                }
            }
            return event
        }
    }

    /// Whether a click should take the keyboard away from a text field.
    ///
    /// - Parameters:
    ///   - isEditing: Whether a text field or editor has the keyboard.
    ///   - clickedTextInput: Whether the click landed on a text field or editor.
    /// - Returns: `true` when a field is being edited and the click went elsewhere.
    static func shouldEndEditing(isEditing: Bool, clickedTextInput: Bool) -> Bool {
        isEditing && !clickedTextInput
    }

    /// Whether a view is a text field or editor, or sits inside one.
    ///
    /// - Parameter view: The view under the click, if any.
    /// - Returns: `true` for text inputs and their subviews.
    static func isTextInput(_ view: NSView?) -> Bool {
        var current: NSView? = view
        while let candidate = current {
            if candidate is NSTextView || candidate is NSTextField {
                return true
            }
            current = candidate.superview
        }
        return false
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

    /// The tab key a press stands for: Command with a digit 1–9 or with W, and
    /// no other modifier. Taken even while typing, like any menu shortcut.
    ///
    /// - Parameters:
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifier flags.
    /// - Returns: The tab key, or `nil`.
    static func tabKey(characters: String, modifiers: NSEvent.ModifierFlags) -> TabKey? {
        let others: NSEvent.ModifierFlags = modifiers.subtracting([.command, .numericPad, .function, .capsLock])
        guard modifiers.contains(.command), others.isEmpty else {
            return nil
        }
        if characters.lowercased() == "w" {
            return .close
        }
        guard let number = Int(characters), (1...9).contains(number) else {
            return nil
        }
        return .select(number)
    }

    /// Whether a key press is the list's Select All: `Cmd+A` while nothing
    /// is being typed (in a text field `Cmd+A` keeps selecting its text).
    ///
    /// - Parameters:
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifier flags.
    ///   - isTyping: Whether a text view has focus.
    /// - Returns: `true` to select every conversation.
    static func selectsAll(characters: String, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> Bool {
        let others: NSEvent.ModifierFlags = modifiers.subtracting([.command, .numericPad, .function, .capsLock])
        return !isTyping && modifiers.contains(.command) && others.isEmpty && characters.lowercased() == "a"
    }

    /// Whether a key press is `Cmd+Return` (or `Cmd+Enter` on the keypad)
    /// with no other modifier: it opens the selected search result in a tab,
    /// like `⇧O`. Taken while the search field is edited too.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced.
    ///   - modifiers: The device-independent modifier flags.
    /// - Returns: `true` for Command with Return or Enter.
    static func opensResultInTab(characters: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        let others: NSEvent.ModifierFlags = modifiers.subtracting([.command, .numericPad, .function, .capsLock])
        return modifiers.contains(.command) && others.isEmpty && (characters == "\r" || characters == "\u{3}")
    }

    /// Whether the control with keyboard focus uses the arrow keys itself:
    /// a text view (the caret) or any AppKit control (the segments of a
    /// date field, a control reached with Full Keyboard Access). Left and
    /// Right are then its own and never expand or collapse a conversation.
    ///
    /// - Parameter responder: The window's first responder.
    /// - Returns: Whether the arrows belong to it.
    static func ownsArrows(_ responder: NSResponder?) -> Bool {
        responder is NSTextView || responder is NSControl
    }

    /// The thread key a press stands for: plain Right or Left arrow while
    /// nothing is being typed.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced.
    ///   - modifiers: The device-independent modifier flags (arrows carry
    ///     `.function` and `.numericPad`, which are ignored).
    ///   - isTyping: Whether a text view has focus (the arrows then move the caret).
    /// - Returns: The key, or `nil`.
    static func threadKey(characters: String, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> ThreadKey? {
        guard !isTyping, modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else {
            return nil
        }
        switch characters {
        case "\u{F703}":
            return .expand
        case "\u{F702}":
            return .collapse
        default:
            // Deliberate fallback: every other key is not a thread key.
            return nil
        }
    }

    /// The list command an arrow press stands for: Up and Down move the
    /// cursor, with Shift they extend the selection (`MessageListKeys`), in
    /// every preset.
    ///
    /// The press is read here and not by the list view, so it works wherever
    /// the keyboard is in the window, as `j` and `k` do; SwiftUI's
    /// `onKeyPress` would only see it while the list itself has focus.
    ///
    /// - Parameters:
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifier flags (arrows carry
    ///     `.function` and `.numericPad`, which are ignored).
    ///   - ownsArrows: Whether the control with the keyboard uses the arrows
    ///     itself (`ownsArrows(_:)`).
    /// - Returns: The command, or `nil` to let the key through.
    static func listArrowCommand(characters: String, modifiers: NSEvent.ModifierFlags, ownsArrows: Bool) -> MailCommand? {
        guard !ownsArrows, modifiers.isDisjoint(with: [.command, .control, .option]) else {
            return nil
        }
        let shift: Bool = modifiers.contains(.shift)
        switch characters {
        case downArrow:
            return MessageListKeys.command(for: .downArrow, shift: shift)
        case upArrow:
            return MessageListKeys.command(for: .upArrow, shift: shift)
        default:
            // Deliberate fallback: every other key is not a list arrow.
            return nil
        }
    }

    /// Whether a key press moves the keyboard from the search field to the
    /// results: plain Arrow Down while a text field is being edited.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced.
    ///   - modifiers: The device-independent modifier flags (arrows carry
    ///     `.function` and `.numericPad`, which are ignored).
    ///   - isTyping: Whether a text view (the field editor) has focus.
    /// - Returns: `true` to hand the press to `AppModel.moveFromSearchToResults()`.
    static func leavesSearch(characters: String, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> Bool {
        isTyping && characters == downArrow && modifiers.isDisjoint(with: [.command, .control, .option, .shift])
    }

    /// The hint panel key a press stands for while the search field is
    /// edited: plain Up, Down, Return, Tab or Esc.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced.
    ///   - modifiers: The device-independent modifier flags (arrows carry
    ///     `.function` and `.numericPad`, which are ignored).
    ///   - isTyping: Whether a text view (the field editor) has focus.
    /// - Returns: The key, or `nil` when it is none of these or nothing is edited.
    static func searchPanelKey(characters: String, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> SearchHintPanel.Key? {
        guard isTyping, modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else {
            return nil
        }
        switch characters {
        case "\u{F700}":
            return .up
        case downArrow:
            return .down
        case "\r":
            return .enter
        case "\t":
            return .tab
        case "\u{1B}":
            return .escape
        default:
            // Deliberate fallback: every other key is typed into the field.
            return nil
        }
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
    /// Called for Arrow Down in the search field.
    let leaveSearch: @MainActor () -> Void
    /// Called first for the hint panel's keys in the search field; returns whether the key was used.
    var searchKey: @MainActor (SearchHintPanel.Key) -> Bool = { _ in false }
    /// Called for Cmd+1…9 and Cmd+W; returns whether the key was used.
    let tabKey: @MainActor (TabKey) -> Bool
    /// Called for Right and Left; returns whether the key was used.
    let threadKey: @MainActor (ThreadKey) -> Bool
    /// Called for Cmd+Return; returns whether the key was used (a selected search result opened in a tab).
    var resultInTab: @MainActor () -> Bool = { false }
    /// The shortcut preset in use (Gmail when unset).
    var preset: (@MainActor () -> KeymapPreset)?
    /// Whether Up and Down move through the window's message list now.
    var listArrows: (@MainActor () -> Bool)?
    /// While this returns `true`, shortcuts are off (the palette handles keys).
    var isSuspended: (@MainActor () -> Bool)?
    /// The app and the message window the keys are read in (`nil` for the
    /// main window), for the keys pressed while a command opens an editor (`EditorsAhead`).
    var editors: (model: AppModel, messageWindow: UUID?)?
    /// Whether the open quick-reply box takes typing keys.
    var quickReplyOwnsTyping: (@MainActor () -> Bool)?
    /// Called for the quick-reply box's keys; returns whether the key was used.
    var quickReplyKey: (@MainActor (QuickReplyKey) -> Bool)?
    /// Whether the find field is being edited.
    var findOwnsTyping: (@MainActor () -> Bool)?
    /// Called for the find field's keys; returns whether the key was used.
    var findKey: (@MainActor (FindKey) -> Bool)?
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
                if let (model, messageWindow) = editors {
                    monitor.keepKeys(of: model, inMessageWindow: messageWindow)
                }
                monitor.preset = preset
                monitor.listArrows = listArrows
                monitor.quickReplyOwnsTyping = quickReplyOwnsTyping
                monitor.quickReplyKey = quickReplyKey
                monitor.findOwnsTyping = findOwnsTyping
                monitor.findKey = findKey
                monitor.start(
                    perform: perform, leaveSearch: leaveSearch, searchKey: searchKey, tabKey: tabKey, threadKey: threadKey,
                    resultInTab: resultInTab)
            }
            .onDisappear { monitor.stop() }
    }
}
