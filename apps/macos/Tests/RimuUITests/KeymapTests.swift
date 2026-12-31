import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// The shortcut presets: the Apple Mail and Outlook keys next to the default
/// Gmail ones, how a key press resolves under each, the labels and the table.
@MainActor
final class KeymapTests: XCTestCase {
    /// A chord from a lowercase key and modifiers.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - modifiers: The modifiers.
    /// - Returns: The chord.
    private func chord(_ key: String, _ modifiers: KeyChord.Modifiers = []) -> KeyChord {
        KeyChord(key: key, modifiers: modifiers)
    }

    /// Gmail is the default, a stored choice is read back, an unknown one counts as unset.
    func testPresetIsStored() {
        let store: MemoryPreferences = MemoryPreferences()
        let settings: KeymapSettings = KeymapSettings(store: store)
        XCTAssertEqual(settings.preset, .gmail)
        settings.preset = .outlook
        XCTAssertEqual(KeymapSettings(store: store).preset, .outlook)
        store.set("emacs", forKey: KeymapSettings.Keys.preset)
        XCTAssertEqual(KeymapSettings(store: store).preset, .gmail)
        XCTAssertEqual(KeymapPreset.allCases.map(\.title), ["Gmail", "Apple Mail", "Outlook"])
    }

    /// Key caps: modifiers in the system's order, letters and digits attached, other keys after a space.
    func testChordLabels() {
        XCTAssertEqual(chord("r", [.command]).label, "⌘R")
        XCTAssertEqual(chord("n", [.shift, .command]).label, "⇧⌘N")
        XCTAssertEqual(chord("a", [.control, .command]).label, "⌃⌘A")
        XCTAssertEqual(chord("f", [.option, .command]).label, "⌥⌘F")
        XCTAssertEqual(chord("5", [.control]).label, "⌃5")
        XCTAssertEqual(chord("]", [.control]).label, "⌃ ]")
        XCTAssertEqual(chord(KeyChord.deleteKey).label, "Delete")
        XCTAssertEqual(chord(KeyChord.deleteKey, [.command]).label, "⌘ Delete")
    }

    /// A key press becomes a chord: the key in lower case, Shift from the flags, arrows' own flags ignored.
    func testChordFromEvent() {
        XCTAssertEqual(KeyChord(characters: "R", flags: [.command, .shift]), chord("r", [.shift, .command]))
        XCTAssertEqual(KeyChord(characters: "]", flags: [.control, .capsLock]), chord("]", [.control]))
        XCTAssertEqual(KeyChord(characters: "\u{7F}", flags: []), chord(KeyChord.deleteKey))
        XCTAssertNil(KeyChord(characters: "", flags: [.command]))
    }

    /// The Apple Mail keys, as Mail's own menus have them.
    func testAppleMailKeys() {
        let expected: [(KeyChord, MailCommand)] = [
            (chord("r", [.command]), .reply), (chord("r", [.shift, .command]), .replyAll),
            (chord("f", [.shift, .command]), .forward), (chord("n", [.command]), .compose),
            (chord("a", [.control, .command]), .archive), (chord(KeyChord.deleteKey), .trash),
            (chord(KeyChord.deleteKey, [.command]), .trash), (chord("l", [.shift, .command]), .toggleStar),
            (chord("u", [.shift, .command]), .toggleRead), (chord("m", [.control, .command]), .move),
            (chord("f", [.option, .command]), .focusSearch), (chord("n", [.shift, .command]), .sync),
            (chord("o", [.command]), .openInNewWindow), (chord("k", [.command]), .openCommandPalette),
            (chord("z", [.command]), .undo), (chord("p", [.command]), .print),
            (chord("p", [.option, .command]), .printConversation), (chord("0", [.option, .command]), .showActivity),
            (chord("c", [.shift, .command]), .copyMessageMarkdown),
            (chord("c", [.option, .command]), .copyConversationMarkdown),
        ]
        for (chord, command) in expected {
            XCTAssertEqual(Keymap.command(for: chord, in: .appleMail), command, chord.label)
            XCTAssertTrue(Keymap.chords(for: command, in: .appleMail).contains(chord), chord.label)
        }
        for command in [MailCommand.nextInThread, .previousInThread, .lastInThread, .firstInThread, .openConversation,
            .openInNewTab, .goToInbox, .toggleSelection, .label, .markRead, .markUnread]
        {
            XCTAssertEqual(Keymap.chords(for: command, in: .appleMail), [], "\(command) has no Apple Mail key")
        }
    }

    /// The Outlook for Mac keys, as Microsoft lists them.
    func testOutlookKeys() {
        let expected: [(KeyChord, MailCommand)] = [
            (chord("r", [.command]), .reply), (chord("r", [.shift, .command]), .replyAll),
            (chord("j", [.command]), .forward), (chord("n", [.command]), .compose),
            (chord("e", [.control]), .archive), (chord(KeyChord.deleteKey), .trash),
            (chord(KeyChord.deleteKey, [.command]), .trash), (chord("5", [.control]), .toggleStar),
            (chord("t", [.command]), .markRead), (chord("t", [.shift, .command]), .markUnread),
            (chord("m", [.shift, .command]), .move), (chord("f", [.option, .command]), .focusSearch),
            (chord("k", [.control, .command]), .sync), (chord("o", [.command]), .openInNewWindow),
            (chord("]", [.control]), .next), (chord("[", [.control]), .previous),
            (chord("k", [.command]), .openCommandPalette), (chord("z", [.command]), .undo),
        ]
        for (chord, command) in expected {
            XCTAssertEqual(Keymap.command(for: chord, in: .outlook), command, chord.label)
        }
        XCTAssertEqual(Keymap.chords(for: .toggleRead, in: .outlook), [])
        XCTAssertEqual(Keymap.chords(for: .label, in: .outlook), [])
    }

    /// No chord stands for two commands in a preset.
    func testNoChordIsBoundTwice() {
        for preset in KeymapPreset.allCases {
            var seen: [KeyChord: MailCommand] = [:]
            for command in MailCommand.allCases {
                for chord in Keymap.chords(for: command, in: preset) {
                    XCTAssertNil(seen[chord], "\(preset) binds \(chord.label) to \(command) and \(String(describing: seen[chord]))")
                    seen[chord] = command
                }
            }
        }
    }

    /// Gmail keeps exactly its menu shortcuts; the single keys stay in `KeyboardMap`.
    func testGmailIsUnchanged() {
        XCTAssertEqual(Keymap.chords(for: .sync, in: .gmail), [chord("r", [.command])])
        XCTAssertEqual(Keymap.chords(for: .reply, in: .gmail), [])
        for command in MailCommand.allCases {
            XCTAssertEqual(command.menuShortcut(in: .gmail), command.menuShortcut, "\(command)")
            XCTAssertEqual(command.shortcutLabel(in: .gmail), command.shortcutLabel, "\(command)")
            XCTAssertEqual(command.menuTitle(in: .gmail), command.menuTitle, "\(command)")
        }
        XCTAssertEqual(MailCommand.sync.menuShortcut, KeyboardShortcut("r", modifiers: .command))
        XCTAssertEqual(MailCommand.compose.menuShortcut, KeyboardShortcut("n", modifiers: .command))
        XCTAssertNil(MailCommand.reply.menuShortcut)
    }

    /// Menu key equivalents are the chords with Command and a letter or digit; Delete and Control keys stay out of menus.
    func testMenuShortcuts() {
        XCTAssertEqual(MailCommand.reply.menuShortcut(in: .appleMail), KeyboardShortcut("r", modifiers: .command))
        XCTAssertEqual(MailCommand.replyAll.menuShortcut(in: .appleMail), KeyboardShortcut("r", modifiers: [.shift, .command]))
        XCTAssertEqual(MailCommand.sync.menuShortcut(in: .appleMail), KeyboardShortcut("n", modifiers: [.shift, .command]))
        XCTAssertEqual(MailCommand.sync.menuShortcut(in: .outlook), KeyboardShortcut("k", modifiers: [.control, .command]))
        XCTAssertNil(MailCommand.trash.menuShortcut(in: .appleMail), "⌘ Delete must keep deleting text in a field")
        XCTAssertNil(MailCommand.archive.menuShortcut(in: .outlook), "⌃E must keep moving the caret in a field")
        XCTAssertEqual(MailCommand.reply.menuTitle(in: .appleMail), "Reply")
        XCTAssertEqual(MailCommand.archive.menuTitle(in: .outlook), "Archive  (⌃E)")
        XCTAssertEqual(MailCommand.label.menuTitle(in: .outlook), "Label")
    }

    /// The label shown next to a command follows the preset; a command without a key has none.
    func testShortcutLabels() {
        XCTAssertEqual(MailCommand.reply.shortcutLabel(in: .appleMail), "⌘R")
        XCTAssertEqual(MailCommand.forward.shortcutLabel(in: .outlook), "⌘J")
        XCTAssertEqual(MailCommand.trash.shortcutLabel(in: .outlook), "Delete")
        XCTAssertEqual(MailCommand.focusSearch.shortcutLabel(in: .appleMail), "⌥⌘F")
        XCTAssertEqual(MailCommand.clearSearch.shortcutLabel(in: .appleMail), "Esc")
        XCTAssertEqual(MailCommand.closeTab.shortcutLabel(in: .outlook), "⌘W")
        XCTAssertEqual(MailCommand.selectAll.shortcutLabel(in: .outlook), "⌘A")
        XCTAssertEqual(MailCommand.label.shortcutLabel(in: .appleMail), "")
        XCTAssertEqual(MailCommand.nextInThread.shortcutLabel(in: .outlook), "")
    }

    /// In a mail window: a preset's chords act while nothing is typed, only the menu-safe ones while typing;
    /// chords every preset shares are left to the menu; Gmail's single keys go on to `KeySequence`.
    func testWindowResolution() {
        let command: NSEvent.ModifierFlags = [.command]
        XCTAssertEqual(Keymap.windowCommand(characters: "r", flags: command, isTyping: false, preset: .gmail), .sync)
        XCTAssertNil(Keymap.windowCommand(characters: "e", flags: [], isTyping: false, preset: .gmail), "single keys go to KeySequence")
        XCTAssertNil(Keymap.windowCommand(characters: "\u{1B}", flags: [], isTyping: false, preset: .gmail))
        XCTAssertNil(Keymap.windowCommand(characters: "n", flags: command, isTyping: false, preset: .gmail), "the menu has ⌘N")
        XCTAssertEqual(Keymap.windowCommand(characters: "r", flags: command, isTyping: false, preset: .appleMail), .reply)
        XCTAssertEqual(Keymap.windowCommand(characters: "R", flags: [.command, .shift], isTyping: false, preset: .outlook), .replyAll)
        XCTAssertEqual(Keymap.windowCommand(characters: "r", flags: command, isTyping: true, preset: .appleMail), .reply)
        XCTAssertEqual(Keymap.windowCommand(characters: "\u{7F}", flags: [], isTyping: false, preset: .appleMail), .trash)
        XCTAssertNil(Keymap.windowCommand(characters: "\u{7F}", flags: [], isTyping: true, preset: .appleMail), "Delete edits text")
        XCTAssertNil(Keymap.windowCommand(characters: "\u{7F}", flags: command, isTyping: true, preset: .outlook))
        XCTAssertEqual(Keymap.windowCommand(characters: "e", flags: [.control], isTyping: false, preset: .outlook), .archive)
        XCTAssertNil(Keymap.windowCommand(characters: "e", flags: [.control], isTyping: true, preset: .outlook), "⌃E moves the caret")
        XCTAssertNil(Keymap.windowCommand(characters: "z", flags: command, isTyping: false, preset: .appleMail), "the Edit menu routes ⌘Z")
        XCTAssertNil(Keymap.windowCommand(characters: "k", flags: command, isTyping: false, preset: .outlook), "the menu has ⌘K")
        XCTAssertEqual(Keymap.windowCommand(characters: "\u{1B}", flags: [], isTyping: false, preset: .outlook), .clearSearch)
        XCTAssertEqual(Keymap.windowCommand(characters: "\u{1B}", flags: [], isTyping: true, preset: .appleMail), .clearSearch)
        for key in ["j", "k", "e", "r", "a", "f", "c", "s", "x", "v", "l", "n", "p", "o", "g", "i", "z", "/", "#", "U", "I"] {
            for preset in [KeymapPreset.appleMail, .outlook] {
                XCTAssertNil(Keymap.windowCommand(characters: key, flags: [], isTyping: false, preset: preset), "\(preset) has no single key \(key)")
            }
        }
    }

    /// Send in compose: ⌘ Enter, but ⇧⌘D with the Apple Mail keys.
    func testSendKey() {
        XCTAssertEqual(ComposeKey.from(keyCode: 36, characters: "\r", modifiers: [.command], preset: .gmail), .send)
        XCTAssertEqual(ComposeKey.from(keyCode: 36, characters: "\r", modifiers: [.command], preset: .outlook), .send)
        XCTAssertNil(ComposeKey.from(keyCode: 36, characters: "\r", modifiers: [.command], preset: .appleMail))
        XCTAssertEqual(ComposeKey.from(keyCode: 2, characters: "D", modifiers: [.command, .shift], preset: .appleMail), .send)
        XCTAssertNil(ComposeKey.from(keyCode: 2, characters: "D", modifiers: [.command, .shift], preset: .gmail))
        XCTAssertEqual(ComposeKey.from(keyCode: 36, characters: "\r", modifiers: [], preset: .appleMail), .accept)
        XCTAssertEqual(ComposeKey.sendLabel(in: .gmail), "⌘ Enter")
        XCTAssertEqual(ComposeKey.sendLabel(in: .appleMail), "⇧⌘D")
        XCTAssertEqual(ComposeKey.sendLabel(in: .outlook), "⌘ Enter")
    }

    /// The table of each preset, as the Figma frames (383:45538, 383:45806, 383:46040) have it; every key is bound.
    func testTables() {
        let apple: [ShortcutGroup] = ShortcutTable.groups(for: .appleMail)
        XCTAssertEqual(apple.map(\.title), ["Navigate", "Act", "Write"])
        XCTAssertEqual(
            apple.flatMap(\.rows).map(\.label),
            [
                "Next / previous conversation", "Expand / collapse conversation", "Open in a new window",
                "Open in a new tab", "Switch tab", "Close tab", "Receive mail", "Search", "From search to results",
                "Save search", "Find in message", "Command palette",
                "Archive", "Delete", "Move to Spam / Not Spam", "Snooze / Unsnooze", "Reply / reply all / forward", "Compose", "Star",
                "Extend selection", "Select all",
                "Move", "Mark read / unread", "Print / print conversation",
                "Copy message / conversation as Markdown", "Save message", "Show headers / raw message", "Undo",
                "Send", "Preview", "Encrypt", "Zen mode",
            ])
        XCTAssertEqual(
            apple.flatMap(\.rows).map(\.keys),
            [
                ["↓", "↑"], ["→", "←"], ["⌘O"], ["⌘ Enter"], ["⌘1–9"], ["⌘W"], ["⇧⌘N"], ["⌥⌘F"], ["↓"], ["⌘S"], ["⌘F"], ["⌘K"],
                ["⌃⌘A"], ["Delete", "⌘ Delete"], ["⇧⌘J"], ["⌃B"], ["⌘R", "⇧⌘R", "⇧⌘F"], ["⌘N"], ["⇧⌘L"], ["⇧ ↓", "⇧ ↑"], ["⌘A"],
                ["⌃⌘M"], ["⇧⌘U"], ["⌘P", "⌥⌘P"], ["⇧⌘C", "⌥⌘C"], ["⇧⌘S"], ["⇧⌘H", "⌥⌘U"], ["⌘Z"],
                ["⇧⌘D"], ["⌘ P"], ["⌥⌘E"], ["⌘ ."],
            ])
        let outlook: [ShortcutGroup] = ShortcutTable.groups(for: .outlook)
        XCTAssertEqual(outlook.flatMap(\.rows).map(\.label), apple.flatMap(\.rows).map(\.label))
        XCTAssertEqual(
            outlook.flatMap(\.rows).map(\.keys),
            [
                ["↓", "↑", "⌃ ]", "⌃ ["], ["→", "←"], ["⌘O"], ["⌘ Enter"], ["⌘1–9"], ["⌘W"], ["⌃⌘K"], ["⌥⌘F"], ["↓"],
                ["⌘S"], ["⌘F"], ["⌘K"],
                ["⌃E"], ["Delete", "⌘ Delete"], ["⇧⌘J"], ["⌃B"], ["⌘R", "⇧⌘R", "⌘J"], ["⌘N"], ["⌃5"], ["⇧ ↓", "⇧ ↑"], ["⌘A"],
                ["⇧⌘M"], ["⌘T", "⇧⌘T"], ["⌘P", "⌥⌘P"], ["⇧⌘C", "⌥⌘C"], ["⇧⌘S"], ["⇧⌘H", "⌥⌘U"], ["⌘Z"],
                ["⌘ Enter"], ["⌘ P"], ["⌥⌘E"], ["⌘ ."],
            ])
        let gmail: [ShortcutGroup] = ShortcutTable.groups(for: .gmail)
        XCTAssertEqual(gmail.flatMap(\.rows).first { $0.label == "Receive mail" }?.keys, ["⌘R"])
        for preset in KeymapPreset.allCases {
            for row in ShortcutTable.groups(for: preset).flatMap(\.rows) {
                XCTAssertTrue(ShortcutTable.isBound(row), "\(preset): \(row.label)")
            }
        }
    }

    /// Vim mode is off at first, is kept, and ends the table of every preset with its keys, all of which the engine has.
    func testVimMode() throws {
        let store: MemoryPreferences = MemoryPreferences()
        XCTAssertFalse(KeymapSettings(store: store).usesVimMode)
        KeymapSettings(store: store).usesVimMode = true
        XCTAssertTrue(KeymapSettings(store: store).usesVimMode)

        for preset in KeymapPreset.allCases {
            XCTAssertEqual(ShortcutTable.groups(for: preset, vim: false).map(\.title), ShortcutTable.groups(for: preset).map(\.title))
            let groups: [ShortcutGroup] = ShortcutTable.groups(for: preset, vim: true)
            XCTAssertEqual(groups.count, ShortcutTable.groups(for: preset).count + 1)
            XCTAssertEqual(groups.last?.title, "Vim, in the text of a message")
        }
        let rows: [ShortcutRow] = ShortcutTable.vimGroup.rows
        XCTAssertEqual(rows.count, 16)
        XCTAssertEqual(Set(rows.map(\.label)).count, rows.count, "the rows are told apart by their labels")
        for row in rows {
            XCTAssertTrue(ShortcutTable.isBound(row), row.label)
            XCTAssertEqual(Set(row.keys).count, row.keys.count, row.label)
        }
        XCTAssertFalse(ShortcutTable.isBound(ShortcutRow(label: "", keys: [], checks: [.vim(keys: "x", before: "|ab", after: "|ab")])))
        XCTAssertFalse(ShortcutTable.isBound(ShortcutRow(label: "", keys: [], checks: [.vimHistory(keys: "u", isRedo: true)])))
    }

    /// The row menu, the bulk buttons, the undo toast and the search field show the preset's keys.
    func testKeycapsFollowThePreset() {
        XCTAssertEqual(RowMenuItem.reply.key(in: .gmail), "R")
        XCTAssertEqual(RowMenuItem.reply.key(in: .appleMail), "⌘R")
        XCTAssertEqual(RowMenuItem.trash.key(in: .outlook), "Delete")
        XCTAssertEqual(RowMenuItem.openInWindow.key(in: .outlook), "⌘O")
        XCTAssertNil(RowMenuItem.openInWindow.key(in: .gmail))
        XCTAssertNil(RowMenuItem.label.key(in: .appleMail))
        XCTAssertNil(RowMenuItem.openInNewTab.key(in: .appleMail))
        XCTAssertEqual(RowMenuItem.markRead.key(in: .appleMail), "⇧⌘U")
        XCTAssertEqual(RowMenuItem.markUnread.key(in: .outlook), "⇧⌘T")
        XCTAssertEqual(RowMenuItem.print.key(in: .outlook), "⌘P")
        XCTAssertEqual(RowMenuItem.showRawMessage.key(in: .appleMail), "⌥⌘U")
        XCTAssertEqual(UndoToastStyle.key(in: .gmail), "z")
        XCTAssertEqual(UndoToastStyle.key(in: .appleMail), "⌘Z")
        XCTAssertEqual(SearchFieldStyle(isFocused: false, preset: .gmail).keycap, "/")
        XCTAssertEqual(SearchFieldStyle(isFocused: false, preset: .outlook).keycap, "⌥⌘F")
        XCTAssertEqual(SearchFieldStyle(isFocused: true, preset: .outlook).keycap, "esc")
    }

    /// `⇧⌘U` flips the open conversation between read and unread; `⌘O` opens the selected one in a window.
    func testToggleReadAndOpenInWindow() async {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        guard let id = model.list.rows.first?.id else {
            return XCTFail("the fixture has a conversation")
        }
        await model.open(id)
        let wasRead: Bool = model.list.selectedRow?.isRead ?? false
        await model.perform(.toggleRead)
        XCTAssertEqual(model.list.selectedRow?.isRead, !wasRead)
        await model.perform(.toggleRead)
        XCTAssertEqual(model.list.selectedRow?.isRead, wasRead)

        XCTAssertTrue(model.messageWindows.windows.isEmpty)
        XCTAssertTrue(model.canPerform(.openInNewWindow))
        await model.perform(.openInNewWindow)
        XCTAssertEqual(model.messageWindows.windows.count, 1)
    }

    /// The palette lists each command with the preset's key, and none for a command without one.
    func testPaletteShowsThePresetKeys() async {
        let model: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        model.keymap.preset = .outlook
        let entries: [PaletteEntry] = model.paletteEntries()
        XCTAssertEqual(entries.first { $0.id == "command.forward" }?.shortcut, "⌘J")
        XCTAssertNil(entries.first { $0.id == "command.goToInbox" }?.shortcut)
        XCTAssertNil(entries.first { $0.id == "command.toggleRead" }, "the toggle is a key only")
        XCTAssertEqual(entries.first { $0.id == "command.openInNewWindow" }?.shortcut, "⌘O")
    }

    /// The Apple Mail toggle marks a read conversation unread and an unread one read; ⌘O opens a window.
    func testNewCommandsAreDescribed() {
        XCTAssertEqual(MailCommand.toggleRead.title, "Mark as Read or Unread")
        XCTAssertEqual(MailCommand.openInNewWindow.title, "Open in New Window")
        XCTAssertTrue(AppModel.actsThroughMailbox(.toggleRead))
        XCTAssertFalse(AppModel.runsInMessageWindow(.openInNewWindow))
        XCTAssertTrue(AppModel.runsInMessageWindow(.toggleRead))
    }
}
