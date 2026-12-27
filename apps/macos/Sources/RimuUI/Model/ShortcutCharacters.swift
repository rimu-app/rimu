import AppKit

/// The characters a key press is matched with against the shortcuts.
///
/// Shortcuts are Latin letters. A Latin layout (U.S., AZERTY, Dvorak) uses
/// the letters it types; under a layout of another script the key's
/// position counts: the Russian "о" is on the J key, so it means `j`. Text
/// is not touched: only the shortcut handling asks here.
enum ShortcutCharacters {
    /// A physical key with the modifiers that change its letter.
    struct Press: Equatable {
        /// The hardware key code.
        let keyCode: UInt16
        /// Whether Shift is held.
        let shift: Bool
        /// Whether Caps Lock is on.
        let capsLock: Bool
    }

    /// What the characters are matched against.
    enum Use {
        /// A single key: a sign the active layout has on another key (the
        /// Hebrew `/`) counts as well.
        case singleKey
        /// A key with Command, Control or Option: the position alone counts, as in the menus.
        case chord
    }

    /// The characters to match for a key press.
    ///
    /// - Parameters:
    ///   - typed: What the active layout typed; empty for a dead key and for
    ///     a key without a character there.
    ///   - press: The physical key.
    ///   - use: What the characters are for.
    ///   - isLatinLayout: Whether the active layout types Latin letters.
    ///   - latinCharacters: What a key types in the user's Latin layout;
    ///     where it knows nothing, the U.S. positions are used.
    /// - Returns: `typed` in a Latin layout and for keys that are the same
    ///   in every layout (Esc, Return, the arrows), else the Latin character
    ///   at the key's position.
    static func resolve(
        typed: String, press: Press, use: Use, isLatinLayout: @autoclosure () -> Bool, latinCharacters: (Press) -> String?
    ) -> String {
        guard !typed.unicodeScalars.contains(where: isSameInEveryLayout) else {
            return typed
        }
        if isLatinLayout(), !typed.unicodeScalars.contains(where: isLetterOfAnotherScript) {
            return typed
        }
        switch use {
        case .singleKey:
            if KeyboardMap.command(characters: typed, hasCommandLikeModifier: false) != nil {
                return typed
            }
        case .chord:
            break
        }
        return latinCharacters(press) ?? USKeyPositions.characters(for: press) ?? typed
    }

    /// Whether a character needs no look at the layout: a control character
    /// (Esc, Return, Tab, Delete), a function key (AppKit reports the
    /// arrows as private-use characters), a Latin letter or a digit.
    ///
    /// - Parameter scalar: The character.
    /// - Returns: `true` to match it as it is.
    private static func isSameInEveryLayout(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value)
            || (scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil))
    }

    /// Whether a character is a letter outside the Latin script.
    ///
    /// - Parameter scalar: The character.
    /// - Returns: `true` for Cyrillic, Greek, kana and the like; `false` for "é", "ö" and signs.
    private static func isLetterOfAnotherScript(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic && scalar.value > 0x024F && !(0x1E00...0x1EFF).contains(scalar.value)
    }
}

extension NSEvent {
    /// The characters to match against single-key shortcuts (`ShortcutCharacters`), from `characters`.
    @MainActor var singleKeyCharacters: String {
        singleKeyCharacters(in: KeyLayouts())
    }

    /// The same with given layouts.
    ///
    /// - Parameter layouts: The layouts.
    /// - Returns: The characters.
    @MainActor func singleKeyCharacters(in layouts: KeyLayouts) -> String {
        shortcutCharacters(typed: characters, use: .singleKey, layouts: layouts)
    }

    /// The characters to match against shortcuts with Command, Control or
    /// Option (`ShortcutCharacters`), from `charactersIgnoringModifiers`.
    @MainActor var chordCharacters: String {
        chordCharacters(in: KeyLayouts())
    }

    /// The same with given layouts.
    ///
    /// - Parameter layouts: The layouts.
    /// - Returns: The characters.
    @MainActor func chordCharacters(in layouts: KeyLayouts) -> String {
        shortcutCharacters(typed: charactersIgnoringModifiers, use: .chord, layouts: layouts)
    }

    /// The characters to match against shortcuts.
    ///
    /// - Parameters:
    ///   - typed: What the event reports as typed.
    ///   - use: What the characters are for.
    ///   - layouts: The layouts to ask.
    /// - Returns: The characters.
    @MainActor
    private func shortcutCharacters(typed: String?, use: ShortcutCharacters.Use, layouts: KeyLayouts) -> String {
        ShortcutCharacters.resolve(
            typed: typed ?? "",
            press: ShortcutCharacters.Press(
                keyCode: keyCode, shift: modifierFlags.contains(.shift), capsLock: modifierFlags.contains(.capsLock)),
            use: use, isLatinLayout: layouts.active()?.isASCIICapable ?? true,
            latinCharacters: { layouts.latin()?.characters(for: $0) })
    }
}
