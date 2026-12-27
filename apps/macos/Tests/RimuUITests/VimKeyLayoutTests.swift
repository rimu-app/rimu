import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// Vim's keys under the two Russian layouts of macOS. The layouts are the
/// system's own, read without switching to them, with the U.S. one as the
/// Latin layout.
@MainActor
final class VimKeyLayoutTests: XCTestCase {
    /// The layouts, by the last part of their identifiers: "Russian" and "Russian – PC".
    private static let russian: [String] = ["Russian", "RussianWin"]
    /// Every key that means something in Normal or Visual, also after an operator, `g`, `i` or `a`.
    private static let keys: String = "0123456789hjklwWbBeEgG^$(){};,fFtTriaIAoOxXsSdDcCyYJ~pPvVu.[]<>\"'`"

    /// Every key means what its position does in the U.S. layout, and types what the Russian layout has there.
    func testEveryKeyGoesByPosition() throws {
        for name in Self.russian {
            for key in Self.keys.map(String.init) {
                let event: NSEvent = try press(key, in: name)
                XCTAssertEqual(try read(event, in: name), .key(.character(key, typed: event.characters ?? "")), "\(key) in \(name)")
            }
        }
    }

    /// So do they where the system names no Latin layout.
    func testEveryKeyWithoutALatinLayout() throws {
        for name in Self.russian {
            let active: KeyLayout = try layout(name)
            for key in Self.keys.map(String.init) {
                let event: NSEvent = try press(key, in: name)
                XCTAssertEqual(
                    VimKeyPress(event, mode: .normal, layouts: KeyLayouts(active: { active }, latin: { nil })),
                    .key(.character(key, typed: event.characters ?? "")), "\(key) in \(name)")
            }
        }
    }

    /// Ctrl+R, Ctrl+D and Ctrl+U go by position, and Ctrl+[ is Esc in every mode.
    func testKeysWithControl() throws {
        for name in Self.russian {
            for key in ["r", "d", "u"] {
                XCTAssertEqual(try read(press(key, in: name, control: true), in: name), .key(.control(key)), "Ctrl+\(key) in \(name)")
            }
            for mode in [VimMode.insert, .normal, .visual, .visualLine] {
                XCTAssertEqual(try read(press("[", in: name, control: true), in: name, mode: mode), .key(.escape), name)
            }
        }
    }

    /// The keys do their work in a Russian text; after `f`, `t` and `r` the character is the one the key types.
    func testCommandsInARussianText() throws {
        // The keys are named by their U.S. positions: `n` types "т", `;` "ж", `.` "ю".
        let cases: [(before: String, keys: String, after: String)] = [
            ("|кот и кит", "$", "кот и ки|т"), ("  кот и |кит", "^", "  |кот и кит"), ("кот и |кит", "0", "|кот и кит"),
            ("|кот и кит", "fn", "ко|т и кит"), ("|кот и кит", "tn", "к|от и кит"), ("|кот и кит", "fn;", "кот и ки|т"),
            ("|кот и кит", "fn;,", "ко|т и кит"), ("кот и ки|т", "Fr", "кот и |кит"), ("кот и ки|т", "Tr", "кот и к|ит"),
            ("|уж ползёт", "f;", "у|ж ползёт"), ("|пою", "f.", "по|ю"), ("|кот", "r;", "|жот"), ("|кот", "r.", "|юот"),
            ("|кот", "x.", "|т"), ("|кот", "~", "К|от"), ("|кот и кит", "dw", "|и кит"), ("|кот и кит", "2dw", "|кит"),
            ("Он. |Она. Оно.", "(", "|Он. Она. Оно."), ("|Он. Она. Оно.", ")", "Он. |Она. Оно."),
            ("а\n\n|б", "{", "а\n|\nб"), ("|а\n\nб", "}", "а\n|\nб"), ("«а (б|в) г»", "di(", "«а (|) г»"),
            ("а [б|в] г", "da[", "а | г"), ("а {б|в} г", "di}", "а {|} г"), ("а <б|в> г", "di<", "а <|> г"),
            ("а \"б|в\" г", "di\"", "а \"|\" г"), ("а 'б|в' г", "di'", "а '|' г"), ("а `б|в` г", "di`", "а `|` г"),
        ]
        for name in Self.russian {
            for (before, keys, after) in cases {
                var rehearsal: VimRehearsal = VimRehearsal(
                    before.replacingOccurrences(of: "|", with: ""), cursor: (before as NSString).range(of: "|").location)
                for key in keys.map(String.init) {
                    guard case .key(let vimKey) = try read(press(key, in: name), in: name) else {
                        return XCTFail("\(key) in \(name) is Vim's")
                    }
                    rehearsal.press(vimKey)
                }
                let result: String = (rehearsal.string as NSString).replacingCharacters(
                    in: NSRange(location: rehearsal.engine.cursor, length: 0), with: "|")
                XCTAssertEqual(result, after, "\(keys) on \(before) in \(name)")
            }
        }
    }

    // MARK: Helpers

    /// One of the system's keyboard layouts.
    ///
    /// - Parameter name: The last part of its identifier.
    /// - Returns: The layout.
    private func layout(_ name: String) throws -> KeyLayout {
        try XCTUnwrap(KeyLayout(source: source(name)))
    }

    /// The input source of a layout, whether or not the user has it turned on.
    ///
    /// - Parameter name: The last part of its identifier.
    /// - Returns: The source.
    private func source(_ name: String) throws -> TISInputSource {
        let wanted: CFDictionary = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
        let found: [TISInputSource]? = TISCreateInputSourceList(wanted, true)?.takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(found?.first, "macOS has the \(name) layout")
    }

    /// Press the key that has a character in the U.S. layout while another layout is active.
    ///
    /// - Parameters:
    ///   - key: The U.S. character.
    ///   - name: The active layout.
    ///   - control: Whether Control is held.
    /// - Returns: The event as the layout makes it.
    private func press(_ key: String, in name: String, control: Bool = false) throws -> NSEvent {
        let positions: [ShortcutCharacters.Press] = USKeyPositions.keyCodes.flatMap { code in
            [false, true].map { ShortcutCharacters.Press(keyCode: code, shift: $0, capsLock: false) }
        }
        let position: ShortcutCharacters.Press = try XCTUnwrap(
            positions.first { USKeyPositions.characters(for: $0) == key }, "\(key) has a key")
        let plain: String = try typed(position, in: name)
        var modifiers: NSEvent.ModifierFlags = position.shift ? .shift : []
        if control {
            modifiers.insert(.control)
        }
        return try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: control ? typed(position, in: name, control: true) : plain, charactersIgnoringModifiers: plain,
                isARepeat: false, keyCode: position.keyCode))
    }

    /// What a layout types for a key, read from its key table.
    ///
    /// - Parameters:
    ///   - press: The key.
    ///   - name: The layout.
    ///   - control: Whether Control is held.
    /// - Returns: The characters.
    private func typed(_ press: ShortcutCharacters.Press, in name: String, control: Bool = false) throws -> String {
        let property: UnsafeMutableRawPointer = try XCTUnwrap(
            TISGetInputSourceProperty(source(name), kTISPropertyUnicodeKeyLayoutData))
        let table: Data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let modifiers: Int = (press.shift ? shiftKey : 0) | (control ? controlKey : 0)
        return try table.withUnsafeBytes { bytes in
            var deadKeys: UInt32 = 0
            var length: Int = 0
            var units: [UniChar] = [UniChar](repeating: 0, count: 4)
            let status: OSStatus = UCKeyTranslate(
                try XCTUnwrap(bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self)), press.keyCode,
                UInt16(kUCKeyActionDown), UInt32(modifiers >> 8), UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeys, units.count, &length, &units)
            XCTAssertEqual(status, noErr)
            return String(utf16CodeUnits: units, count: length)
        }
    }

    /// Read a key press while a layout is active.
    ///
    /// - Parameters:
    ///   - event: The key press.
    ///   - name: The active layout.
    ///   - mode: The mode.
    /// - Returns: What it is to Vim mode.
    private func read(_ event: NSEvent, in name: String, mode: VimMode = .normal) throws -> VimKeyPress {
        let active: KeyLayout = try layout(name)
        let latin: KeyLayout = try layout("US")
        return VimKeyPress(event, mode: mode, layouts: KeyLayouts(active: { active }, latin: { latin }))
    }
}
