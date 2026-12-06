import AppKit
import SwiftUI

/// A key with its modifiers, as a preset binds it (`⇧⌘R`, `⌃E`, Delete).
public struct KeyChord: Hashable, Sendable {
    /// The modifier keys of a chord.
    public struct Modifiers: OptionSet, Hashable, Sendable {
        /// The bit set.
        public let rawValue: Int

        /// Create from bits.
        ///
        /// - Parameter rawValue: The bit set.
        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// Control.
        public static let control: Modifiers = Modifiers(rawValue: 1)
        /// Option.
        public static let option: Modifiers = Modifiers(rawValue: 2)
        /// Shift.
        public static let shift: Modifiers = Modifiers(rawValue: 4)
        /// Command.
        public static let command: Modifiers = Modifiers(rawValue: 8)
    }

    /// The character AppKit reports for the Delete (Backspace) key.
    public static let deleteKey: String = "\u{7F}"

    /// The key: the character it types without modifiers, in lower case.
    public let key: String
    /// The modifiers held with it.
    public let modifiers: Modifiers

    /// Create a chord.
    ///
    /// - Parameters:
    ///   - key: The character the key types without modifiers, in lower case.
    ///   - modifiers: The modifiers held with it.
    public init(key: String, modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// The chord of a key press.
    ///
    /// - Parameters:
    ///   - characters: The event's characters ignoring modifiers (Shift still applied).
    ///   - flags: The event's modifier flags; only Control, Option, Shift and Command count.
    /// - Returns: The chord, or `nil` when the press typed nothing.
    public init?(characters: String, flags: NSEvent.ModifierFlags) {
        guard !characters.isEmpty else {
            return nil
        }
        var modifiers: Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self.init(key: characters.lowercased(), modifiers: modifiers)
    }

    /// The modifiers as AppKit event flags.
    public var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    /// Whether the key is one letter or digit.
    private var isLetterOrDigit: Bool {
        key.count == 1 && key.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }

    /// The key cap: the modifiers in the system's order, then the key; a
    /// letter or digit is attached in upper case ("⇧⌘N"), any other key
    /// follows a space ("⌘ Delete", "⌃ ]").
    public var label: String {
        var glyphs: String = ""
        if modifiers.contains(.control) { glyphs += "⌃" }
        if modifiers.contains(.option) { glyphs += "⌥" }
        if modifiers.contains(.shift) { glyphs += "⇧" }
        if modifiers.contains(.command) { glyphs += "⌘" }
        if isLetterOrDigit {
            return glyphs + key.uppercased()
        }
        let name: String = key == Self.deleteKey ? "Delete" : key
        return glyphs.isEmpty ? name : "\(glyphs) \(name)"
    }

    /// Whether the chord can be a menu key equivalent without taking a key
    /// from text being edited: Command with a letter or digit. Delete,
    /// `⌘ Delete` and Control keys such as `⌃E` edit text in a field, so
    /// they only act while nothing is typed.
    public var isMenuSafe: Bool {
        modifiers.contains(.command) && isLetterOrDigit
    }

    /// The chord as a menu key equivalent, when it is menu-safe.
    public var menuShortcut: KeyboardShortcut? {
        guard isMenuSafe, let character = key.first else {
            return nil
        }
        var events: EventModifiers = []
        if modifiers.contains(.control) { events.insert(.control) }
        if modifiers.contains(.option) { events.insert(.option) }
        if modifiers.contains(.shift) { events.insert(.shift) }
        if modifiers.contains(.command) { events.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: events)
    }
}
