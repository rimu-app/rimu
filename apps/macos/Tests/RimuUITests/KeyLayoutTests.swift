import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// Shortcuts by the key's position while a layout without Latin letters is
/// active. The layouts are the system's own, read without switching to them.
@MainActor
final class KeyLayoutTests: XCTestCase {
    /// One of the system's keyboard layouts.
    ///
    /// - Parameter name: The last part of its identifier ("Russian").
    /// - Returns: The layout.
    private func layout(_ name: String) throws -> KeyLayout {
        let wanted: CFDictionary = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
        let found: [TISInputSource]? = TISCreateInputSourceList(wanted, true)?.takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(found?.first.flatMap(KeyLayout.init(source:)), "macOS has the \(name) layout")
    }

    /// What a key gives a shortcut in a layout, with the U.S. layout as the Latin one.
    ///
    /// - Parameters:
    ///   - keyCode: The key.
    ///   - name: The active layout.
    ///   - shift: Whether Shift is held.
    ///   - use: What the characters are for.
    /// - Returns: The characters matched against shortcuts.
    private func pressed(
        _ keyCode: Int, in name: String, shift: Bool = false, use: ShortcutCharacters.Use = .singleKey
    ) throws -> String {
        let active: KeyLayout = try layout(name)
        let latin: KeyLayout = try layout("US")
        let press: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: UInt16(keyCode), shift: shift, capsLock: false)
        return ShortcutCharacters.resolve(
            typed: active.characters(for: press) ?? "", press: press, use: use, isLatinLayout: active.isASCIICapable,
            latinCharacters: { latin.characters(for: $0) })
    }

    /// Every single key works by position in layouts of other scripts.
    func testSingleKeysByPositionInOtherScripts() throws {
        for name in ["Russian", "RussianWin", "Ukrainian-PC", "Greek", "Hebrew", "Arabic", "2SetHangul", "Thai"] {
            let expected: [(Int, Bool, MailCommand)] = [
                (kVK_ANSI_J, false, .next), (kVK_ANSI_E, false, .archive), (kVK_ANSI_3, true, .trash),
                (kVK_ANSI_1, true, .spam), (kVK_ANSI_U, true, .markUnread), (kVK_ANSI_J, true, .extendSelectionDown),
                (kVK_ANSI_Slash, false, .focusSearch), (kVK_ANSI_V, false, .move),
            ]
            for (keyCode, shift, command) in expected {
                XCTAssertEqual(
                    KeyboardMap.command(characters: try pressed(keyCode, in: name, shift: shift), hasCommandLikeModifier: false),
                    command, "\(name) key \(keyCode)")
            }
            XCTAssertEqual(try pressed(kVK_ANSI_G, in: name), "g", "\(name): the first key of g i")
        }
    }

    /// A sign the layout has on another key still is its shortcut: `/` is on the Hebrew Q key.
    func testShortcutSignsOfTheLayoutStillWork() throws {
        XCTAssertEqual(try pressed(kVK_ANSI_Q, in: "Hebrew"), "/")
    }

    /// Latin layouts keep their own letters, also where they are elsewhere or have accents.
    func testLatinLayoutsKeepTheirLetters() throws {
        XCTAssertEqual(try pressed(kVK_ANSI_Q, in: "French"), "a")
        XCTAssertEqual(try pressed(kVK_ANSI_J, in: "Dvorak"), "h")
        XCTAssertEqual(try pressed(kVK_ANSI_Semicolon, in: "German"), "ö")
        XCTAssertEqual(try pressed(kVK_ANSI_3, in: "German", shift: true), "§")
        XCTAssertEqual(try pressed(kVK_ANSI_2, in: "French", use: .chord), "é")
        XCTAssertEqual(try pressed(kVK_ANSI_LeftBracket, in: "French"), "^", "a dead key keeps its sign")
    }

    /// With Command or Control the key's position alone counts, as in the menus.
    func testChordsByPosition() throws {
        XCTAssertEqual(try pressed(kVK_ANSI_W, in: "Russian", use: .chord), "w")
        XCTAssertEqual(try pressed(kVK_ANSI_P, in: "Russian", use: .chord), "p")
        XCTAssertEqual(try pressed(kVK_ANSI_Period, in: "RussianWin", use: .chord), ".")
        XCTAssertEqual(try pressed(kVK_ANSI_Slash, in: "RussianWin", use: .chord), "/")
        XCTAssertEqual(try pressed(kVK_ANSI_RightBracket, in: "Russian", use: .chord), "]")
        XCTAssertEqual(try pressed(kVK_ANSI_Q, in: "Hebrew", use: .chord), "q")
    }

    /// Esc, Return, Delete and the arrows are the same in every layout, and
    /// a Latin letter or a digit is not looked up again.
    func testOtherKeysAreLeftAlone() {
        for typed in ["\u{1B}", "\r", "\t", "\u{7F}", "\u{F701}", "j", "1"] {
            for use in [ShortcutCharacters.Use.singleKey, .chord] {
                let press: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: 0, shift: false, capsLock: false)
                XCTAssertEqual(
                    ShortcutCharacters.resolve(
                        typed: typed, press: press, use: use, isLatinLayout: false, latinCharacters: { _ in "wrong" }),
                    typed)
            }
        }
    }

    /// An input method can type another script over a Latin layout; its letters count by position too.
    func testLettersOfAnotherScriptOverALatinLayout() {
        let press: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: 38, shift: false, capsLock: false)
        XCTAssertEqual(
            ShortcutCharacters.resolve(
                typed: "ま", press: press, use: .singleKey, isLatinLayout: true, latinCharacters: { _ in "j" }), "j")
    }

    /// Without a Latin layout to ask, the U.S. positions are used; an unknown key keeps what it typed.
    func testUSPositionsAreTheFallback() {
        let press: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: 14, shift: false, capsLock: false)
        XCTAssertEqual(
            ShortcutCharacters.resolve(typed: "у", press: press, use: .singleKey, isLatinLayout: false, latinCharacters: { _ in nil }), "e")
        let sign: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: 20, shift: true, capsLock: false)
        XCTAssertEqual(
            ShortcutCharacters.resolve(typed: "№", press: sign, use: .singleKey, isLatinLayout: false, latinCharacters: { _ in nil }), "#")
        let unknown: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: 200, shift: false, capsLock: false)
        XCTAssertEqual(
            ShortcutCharacters.resolve(typed: "у", press: unknown, use: .singleKey, isLatinLayout: false, latinCharacters: { _ in nil }), "у")
    }

    /// The table of U.S. positions agrees with the system's U.S. layout.
    func testUSPositionsMatchTheSystemLayout() throws {
        let system: KeyLayout = try layout("US")
        for keyCode in USKeyPositions.keyCodes {
            for shift in [false, true] {
                let press: ShortcutCharacters.Press = ShortcutCharacters.Press(keyCode: keyCode, shift: shift, capsLock: false)
                XCTAssertEqual(USKeyPositions.characters(for: press), system.characters(for: press), "key \(keyCode)")
            }
        }
    }
}
