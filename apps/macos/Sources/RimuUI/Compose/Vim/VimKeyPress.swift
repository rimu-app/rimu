import AppKit
import Carbon

/// What a key press is to a text with Vim mode.
enum VimKeyPress: Equatable {
    /// The text view's, as without Vim mode.
    case native
    /// The text view's, which may move or select but not type.
    case nativeWithoutText
    /// The engine's.
    case key(VimKey)

    /// Read a key press.
    ///
    /// Keys with Command always go the app's usual way, and so does all
    /// typing in Insert. Elsewhere only keys that move by themselves (Page
    /// Down, arrows with modifiers) and VoiceOver's (Control and Option) do.
    ///
    /// - Parameters:
    ///   - event: The key press.
    ///   - mode: The mode.
    ///   - layouts: The keyboard layouts to read it with.
    @MainActor
    init(_ event: NSEvent, mode: VimMode, layouts: KeyLayouts = KeyLayouts()) {
        let modifiers: NSEvent.ModifierFlags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !modifiers.contains(.command) else {
            self = .native
            return
        }
        if Self.isEscape(event, modifiers: modifiers, layouts: layouts) {
            self = .key(.escape)
            return
        }
        guard mode != .insert else {
            self = .native
            return
        }
        guard !modifiers.isSuperset(of: [.control, .option]) else {
            self = .nativeWithoutText
            return
        }
        switch Int(event.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            self = modifiers.isEmpty ? .key(Self.arrow(event.keyCode)) : .nativeWithoutText
        case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown:
            self = .nativeWithoutText
        case kVK_Tab where modifiers.contains(.control):
            self = .nativeWithoutText
        case kVK_Return, kVK_ANSI_KeypadEnter:
            self = .key(.enter)
        default:
            // Deliberate fallback: every other key is told apart by what it types.
            self = .key(Self.character(of: event, modifiers: modifiers, layouts: layouts))
        }
    }

    /// Whether a key press is Esc: the key alone, or Ctrl+[.
    ///
    /// - Parameters:
    ///   - event: The key press.
    ///   - modifiers: Its modifiers.
    ///   - layouts: The keyboard layouts.
    /// - Returns: `true` for Esc.
    @MainActor
    private static func isEscape(_ event: NSEvent, modifiers: NSEvent.ModifierFlags, layouts: KeyLayouts) -> Bool {
        if Int(event.keyCode) == kVK_Escape {
            return modifiers.isEmpty
        }
        return modifiers == .control && (event.characters == KeyboardMap.escape || event.chordCharacters(in: layouts) == "[")
    }

    /// An arrow for the engine.
    ///
    /// - Parameter keyCode: The arrow's key code.
    /// - Returns: The key.
    private static func arrow(_ keyCode: UInt16) -> VimKey {
        switch Int(keyCode) {
        case kVK_LeftArrow: return .left
        case kVK_RightArrow: return .right
        case kVK_UpArrow: return .up
        default:
            // Deliberate fallback: only the four arrows come here.
            return .down
        }
    }

    /// The engine's key for a key press that types something, or would with a modifier.
    ///
    /// - Parameters:
    ///   - event: The key press.
    ///   - modifiers: Its modifiers.
    ///   - layouts: The keyboard layouts.
    /// - Returns: The key; one that means nothing to the engine for a key without a character.
    @MainActor
    private static func character(of event: NSEvent, modifiers: NSEvent.ModifierFlags, layouts: KeyLayouts) -> VimKey {
        if modifiers.contains(.control) {
            return .control(event.chordCharacters(in: layouts).lowercased())
        }
        var typed: String = event.characters ?? ""
        if typed.isEmpty, !modifiers.contains(.option) {
            // A dead key ("^" on a German or French layout) stands for its own sign.
            typed = layouts.active()?.characters(for: ShortcutCharacters.Press(
                keyCode: event.keyCode, shift: modifiers.contains(.shift), capsLock: event.modifierFlags.contains(.capsLock))) ?? ""
        }
        guard let first = typed.unicodeScalars.first, !isWithoutText(first) else {
            return .control("")
        }
        if modifiers.contains(.option) || event.characters?.isEmpty != false {
            // A sign of the layout itself: "{" with Option, or the dead key's.
            return .character(typed, typed: typed)
        }
        return .character(event.singleKeyCharacters(in: layouts), typed: typed)
    }

    /// Whether a character stands for a key that types no text: Tab, Delete, F1.
    ///
    /// - Parameter scalar: The character.
    /// - Returns: `true` for control characters and AppKit's function keys.
    private static func isWithoutText(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value)
    }
}
