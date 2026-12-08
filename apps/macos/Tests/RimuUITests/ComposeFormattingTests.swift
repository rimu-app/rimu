import AppKit
import XCTest

@testable import RimuUI

/// The formatting toolbar's commands: names, shortcuts, icons, and the
/// single replacement a formatting action becomes.
final class ComposeFormattingTests: XCTestCase {
    /// Every action has a name, an icon of its own and a tooltip that names
    /// the shortcut where there is one.
    func testEveryFormatHasNameIconAndTooltip() {
        var icons: Set<Icon> = []
        for format in MarkdownFormat.allCases {
            XCTAssertFalse(format.title.isEmpty)
            XCTAssertTrue(icons.insert(format.icon).inserted, "\(format) shares an icon")
            if let key = format.shortcutKey {
                XCTAssertEqual(format.tooltip, "\(format.title) (⌘\(String(key).uppercased()))")
            } else {
                XCTAssertEqual(format.tooltip, format.title)
            }
        }
        XCTAssertEqual(MarkdownFormat.bold.tooltip, "Bold (⌘B)")
        XCTAssertEqual(MarkdownFormat.italic.tooltip, "Italic (⌘I)")
        XCTAssertEqual(MarkdownFormat.link.tooltip, "Link (⌘K)")
        XCTAssertEqual(MarkdownFormat.strikethrough.tooltip, "Strikethrough")
    }

    /// Command alone with the letter is the shortcut, on any layout.
    func testShortcuts() {
        XCTAssertEqual(MarkdownFormat.forShortcut(characters: ["b", "b"], modifiers: [.command]), .bold)
        XCTAssertEqual(MarkdownFormat.forShortcut(characters: ["I", "i"], modifiers: [.command, .capsLock]), .italic)
        XCTAssertEqual(MarkdownFormat.forShortcut(characters: ["k", "л"], modifiers: [.command]), .link, "a Russian layout")
        XCTAssertEqual(MarkdownFormat.forShortcut(characters: [nil, "b"], modifiers: [.command]), .bold)
        XCTAssertNil(MarkdownFormat.forShortcut(characters: ["b", "b"], modifiers: []))
        XCTAssertNil(MarkdownFormat.forShortcut(characters: ["b", "b"], modifiers: [.command, .shift]))
        XCTAssertNil(MarkdownFormat.forShortcut(characters: ["b", "b"], modifiers: [.command, .option]))
        XCTAssertNil(MarkdownFormat.forShortcut(characters: ["b", "b"], modifiers: [.control]))
        XCTAssertNil(MarkdownFormat.forShortcut(characters: ["p", "p"], modifiers: [.command]))
        XCTAssertNil(MarkdownFormat.forShortcut(characters: [nil, nil], modifiers: [.command]))
    }

    /// The formatting letters are not compose keys in any preset, so the
    /// compose window's key monitor lets them through to the editor.
    func testShortcutsDoNotClashWithComposeKeys() {
        for preset in KeymapPreset.allCases {
            for format in MarkdownFormat.allCases {
                guard let key = format.shortcutKey else {
                    continue
                }
                XCTAssertNil(
                    ComposeKey.from(keyCode: 0, characters: String(key), modifiers: [.command], preset: preset),
                    "⌘\(key) in \(preset)")
            }
        }
    }

    /// Two texts differ by one replacement between their common start and end.
    func testReplacementBetweenTexts() {
        XCTAssertNil(TextReplacement.between("same", "same"))
        XCTAssertEqual(
            TextReplacement.between("say hello", "say **hello**"),
            TextReplacement(range: NSRange(location: 4, length: 5), replacement: "**hello**"))
        XCTAssertEqual(
            TextReplacement.between("a\nb", "- a\n- b"),
            TextReplacement(range: NSRange(location: 0, length: 2), replacement: "- a\n- "))
        XCTAssertEqual(TextReplacement.between("", "x"), TextReplacement(range: NSRange(location: 0, length: 0), replacement: "x"))
        XCTAssertEqual(TextReplacement.between("abc", ""), TextReplacement(range: NSRange(location: 0, length: 3), replacement: ""))
        XCTAssertEqual(
            TextReplacement.between("aa", "aaa"), TextReplacement(range: NSRange(location: 2, length: 0), replacement: "a"))
    }

    /// A replacement never cuts a surrogate pair, and applying it gives the new text.
    func testReplacementKeepsSurrogatePairsWhole() throws {
        // 😀 is D83D DE00 and 😁 is D83D DE01: they share their first half.
        let change: TextReplacement = try XCTUnwrap(TextReplacement.between("a😀b", "a😁b"))
        XCTAssertEqual(change, TextReplacement(range: NSRange(location: 1, length: 2), replacement: "😁"))
        // 🐀 is D83D DC00: the same first half as 😀 again.
        let pairs: [(String, String)] = [
            ("x😀", "x🐀"), ("😀y", "🐀y"), ("привет 😀 мир", "привет **😀** мир"), ("🎉🎉", "🎉"), ("e\u{301}", "e"),
        ]
        for (old, new) in pairs {
            let found: TextReplacement = try XCTUnwrap(TextReplacement.between(old, new))
            let applied: String = (old as NSString).replacingCharacters(in: found.range, with: found.replacement)
            XCTAssertEqual(applied, new)
            XCTAssertEqual(Array(applied.utf16), Array(new.utf16))
            XCTAssertNotNil(String(utf16CodeUnits: Array(found.replacement.utf16), count: found.replacement.utf16.count))
        }
    }
}
