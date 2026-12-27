import Carbon
import Foundation

/// The layouts a key press is read with: the system's, unless a test gives others.
@MainActor
struct KeyLayouts {
    /// The layout keys are typed with.
    var active: @MainActor () -> KeyLayout? = { KeyLayout.active }
    /// The Latin layout whose positions count under a layout of another script.
    var latin: @MainActor () -> KeyLayout? = { KeyLayout.latin }
}

/// A keyboard layout of the system: what each physical key types in it.
///
/// Only read, never switched: the active layout stays the user's. The
/// system's input source calls belong to the main thread.
@MainActor
struct KeyLayout {
    /// Whether the layout types Latin letters (U.S., AZERTY, Dvorak), not
    /// those of another script (Russian, Greek, Hebrew).
    let isASCIICapable: Bool
    /// The layout's key table (`uchr`).
    private let table: Data

    /// Read a layout.
    ///
    /// - Parameter source: The system's input source.
    /// - Returns: `nil` when the source has no key table (an input method).
    init?(source: TISInputSource) {
        guard let table = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        self.table = Unmanaged<CFData>.fromOpaque(table).takeUnretainedValue() as Data
        isASCIICapable =
            TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)
            .map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) } ?? true
    }

    /// The layout keys are typed with now; under an input method, the one it uses.
    static var active: KeyLayout? {
        TISCopyCurrentKeyboardLayoutInputSource().flatMap { KeyLayout(source: $0.takeRetainedValue()) }
    }

    /// The Latin layout the user had last, which the system itself uses for
    /// menu shortcuts under a layout of another script.
    static var latin: KeyLayout? {
        TISCopyCurrentASCIICapableKeyboardLayoutInputSource().flatMap { KeyLayout(source: $0.takeRetainedValue()) }
    }

    /// What a key types in this layout.
    ///
    /// - Parameter press: The key with Shift and Caps Lock.
    /// - Returns: The characters, or `nil` when the key types nothing.
    func characters(for press: ShortcutCharacters.Press) -> String? {
        let modifiers: Int = (press.shift ? shiftKey : 0) | (press.capsLock ? alphaLock : 0)
        return table.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return nil
            }
            var deadKeys: UInt32 = 0
            var length: Int = 0
            var units: [UniChar] = [UniChar](repeating: 0, count: 4)
            let status: OSStatus = UCKeyTranslate(
                layout, press.keyCode, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8), UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, units.count, &length, &units)
            guard status == noErr, length > 0 else {
                return nil
            }
            return String(utf16CodeUnits: units, count: length)
        }
    }
}
