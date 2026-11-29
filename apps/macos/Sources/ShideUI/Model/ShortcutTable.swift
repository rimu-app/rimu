import AppKit
import SwiftUI

/// One key cap of a shortcut row, or the "…" between two of them.
public enum ShortcutKey: Hashable, Sendable {
    /// A key cap with its text ("j", "⌘K").
    case key(String)
    /// The "…" between the ends of a range (⌘1 … ⌘9).
    case ellipsis
}

/// How a row's keys are bound in the app, so the table can be checked against the real bindings.
public enum ShortcutCheck: Sendable {
    /// A single key in the main window (`KeyboardMap`).
    case plain(characters: String, command: MailCommand)
    /// A menu key equivalent (`MailCommand.menuShortcut`).
    case menu(MailCommand, KeyEquivalent)
    /// A tab key in the main window (`KeyCommandMonitor.tabKey`).
    case tab(characters: String, key: TabKey)
    /// A compose window key (`ComposeKey.from`).
    case compose(keyCode: UInt16, characters: String, key: ComposeKey)
}

/// A row of the shortcut table: the action and its keys.
public struct ShortcutRow: Sendable {
    /// What the keys do (the Figma label).
    public let label: String
    /// The key caps, in order.
    public let keys: [ShortcutKey]
    /// The bindings behind the keys.
    let checks: [ShortcutCheck]
}

/// A group of the shortcut table ("Navigate", "Act", "Write").
public struct ShortcutGroup: Sendable {
    /// The group header.
    public let title: String
    /// The rows.
    public let rows: [ShortcutRow]
}

/// The Settings shortcut table: the Figma groups, labels and order, only for
/// the shortcuts the app has, with the app's own keys. `isBound` checks a row
/// against the real key handling, so the table cannot drift from it.
public enum ShortcutTable {
    /// The groups, in order.
    public static let groups: [ShortcutGroup] = [
        ShortcutGroup(title: "Navigate", rows: [
            ShortcutRow(
                label: "Next / previous conversation", keys: [.key("j"), .key("k")],
                checks: [.plain(characters: "j", command: .next), .plain(characters: "k", command: .previous)]),
            ShortcutRow(
                label: "Open in a new tab", keys: [.key("⇧"), .key("O")],
                checks: [.plain(characters: "O", command: .openInNewTab)]),
            ShortcutRow(
                label: "Switch tab", keys: [.key("⌘1"), .ellipsis, .key("⌘9")],
                checks: [.tab(characters: "1", key: .select(1)), .tab(characters: "9", key: .select(9))]),
            ShortcutRow(label: "Close tab", keys: [.key("⌘W")], checks: [.tab(characters: "w", key: .close)]),
            ShortcutRow(label: "Search", keys: [.key("/")], checks: [.plain(characters: "/", command: .focusSearch)]),
            ShortcutRow(label: "Command palette", keys: [.key("⌘K")], checks: [.menu(.openCommandPalette, "k")]),
        ]),
        ShortcutGroup(title: "Act", rows: [
            ShortcutRow(label: "Archive", keys: [.key("e")], checks: [.plain(characters: "e", command: .archive)]),
            ShortcutRow(label: "Delete", keys: [.key("#")], checks: [.plain(characters: "#", command: .trash)]),
            ShortcutRow(
                label: "Reply / reply all / forward", keys: [.key("r"), .key("a"), .key("f")],
                checks: [
                    .plain(characters: "r", command: .reply), .plain(characters: "a", command: .replyAll),
                    .plain(characters: "f", command: .forward),
                ]),
            ShortcutRow(label: "Compose", keys: [.key("c")], checks: [.plain(characters: "c", command: .compose)]),
            ShortcutRow(label: "Star", keys: [.key("s")], checks: [.plain(characters: "s", command: .toggleStar)]),
            ShortcutRow(label: "Undo", keys: [.key("⌘Z")], checks: [.menu(.undo, "z")]),
        ]),
        ShortcutGroup(title: "Write", rows: [
            ShortcutRow(
                label: "Send", keys: [.key("⌘"), .key("Enter")], checks: [.compose(keyCode: 36, characters: "\r", key: .send)]),
            ShortcutRow(
                label: "Toggle Zen mode", keys: [.key("⌘"), .key(".")],
                checks: [.compose(keyCode: 47, characters: ".", key: .toggleZen)]),
            ShortcutRow(
                label: "Toggle preview", keys: [.key("⌘"), .key("P")],
                checks: [.compose(keyCode: 35, characters: "p", key: .togglePreview)]),
        ]),
    ]

    /// Whether every key of a row is bound to its action in the app.
    ///
    /// - Parameter row: The row.
    /// - Returns: `true` when all its checks hold.
    @MainActor
    public static func isBound(_ row: ShortcutRow) -> Bool {
        !row.checks.isEmpty && row.checks.allSatisfy(holds)
    }

    /// Whether one binding exists.
    ///
    /// - Parameter check: The binding.
    /// - Returns: `true` when the app maps the key to the action.
    @MainActor
    static func holds(_ check: ShortcutCheck) -> Bool {
        switch check {
        case .plain(let characters, let command):
            return KeyboardMap.command(characters: characters, hasCommandLikeModifier: false) == command
        case .menu(let command, let key):
            guard let shortcut = command.menuShortcut else {
                return false
            }
            return shortcut.key == key && shortcut.modifiers == .command
        case .tab(let characters, let key):
            return KeyCommandMonitor.tabKey(characters: characters, modifiers: [.command]) == key
        case .compose(let keyCode, let characters, let key):
            return ComposeKey.from(keyCode: keyCode, characters: characters, modifiers: [.command]) == key
        }
    }
}
