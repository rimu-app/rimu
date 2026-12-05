import AppKit
import SwiftUI

/// How a row's keys are bound in the app, so the table can be checked against the real bindings.
public enum ShortcutCheck: Sendable {
    /// A single key in the main window (`KeyboardMap`).
    case plain(characters: String, command: MailCommand)
    /// Two keys in a row in the main window (`KeySequence`).
    case sequence(first: String, second: String, command: MailCommand)
    /// An arrow key in the message list (`MessageListKeys`).
    case listKey(KeyEquivalent, command: MailCommand)
    /// Right or Left in the main window (`KeyCommandMonitor.threadKey`).
    case thread(characters: String, key: ThreadKey)
    /// Arrow Down from the search field (`KeyCommandMonitor.leavesSearch`).
    case leaveSearch
    /// A menu key equivalent (`MailCommand.menuShortcut`).
    case menu(MailCommand, KeyEquivalent)
    /// A menu key equivalent with Option and Command (`MailCommand.menuShortcut`).
    case optionMenu(MailCommand, KeyEquivalent)
    /// A tab key in the main window (`KeyCommandMonitor.tabKey`).
    case tab(characters: String, key: TabKey)
    /// A compose window key (`ComposeKey.from`).
    case compose(keyCode: UInt16, characters: String, key: ComposeKey)
    /// `Cmd+A` in the main window while nothing is typed (`KeyCommandMonitor.selectsAll`).
    case selectAll
    /// `Cmd+Return` on a selected search result (`KeyCommandMonitor.opensResultInTab`).
    case resultInTab
}

/// A row of the shortcut table: the action and its key caps.
public struct ShortcutRow: Sendable {
    /// What the keys do (the Figma label).
    public let label: String
    /// The key caps, in order ("j", "⇧ O", "⌘ Enter").
    public let keys: [String]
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

/// The Settings shortcut table, as the Figma "Shortcuts" frame (16:1731) has
/// it. `isBound` checks every row against the real key handling, so the
/// table cannot drift from it.
public enum ShortcutTable {
    /// The groups, in order.
    public static let groups: [ShortcutGroup] = [
        ShortcutGroup(title: "Navigate", rows: [
            ShortcutRow(
                label: "Next / previous conversation", keys: ["j", "k", "↓", "↑"],
                checks: [
                    .plain(characters: "j", command: .next), .plain(characters: "k", command: .previous),
                    .listKey(.downArrow, command: .next), .listKey(.upArrow, command: .previous),
                ]),
            ShortcutRow(
                label: "Expand / collapse conversation", keys: ["→", "←"],
                checks: [.thread(characters: "\u{F703}", key: .expand), .thread(characters: "\u{F702}", key: .collapse)]),
            ShortcutRow(
                label: "Next / previous message", keys: ["n", "p"],
                checks: [.plain(characters: "n", command: .nextInThread), .plain(characters: "p", command: .previousInThread)]),
            ShortcutRow(
                label: "Last / first message", keys: ["⇧ N", "⇧ P"],
                checks: [.plain(characters: "N", command: .lastInThread), .plain(characters: "P", command: .firstInThread)]),
            ShortcutRow(label: "Open conversation", keys: ["o"], checks: [.plain(characters: "o", command: .openConversation)]),
            ShortcutRow(
                label: "Open in a new tab", keys: ["⇧ O", "⌘ Enter"],
                checks: [.plain(characters: "O", command: .openInNewTab), .resultInTab]),
            ShortcutRow(
                label: "Switch tab", keys: ["⌘1–9"],
                checks: [.tab(characters: "1", key: .select(1)), .tab(characters: "9", key: .select(9))]),
            ShortcutRow(label: "Close tab", keys: ["⌘W"], checks: [.tab(characters: "w", key: .close)]),
            ShortcutRow(
                label: "Go to Inbox", keys: ["g", "i"], checks: [.sequence(first: "g", second: "i", command: .goToInbox)]),
            ShortcutRow(label: "Search", keys: ["/"], checks: [.plain(characters: "/", command: .focusSearch)]),
            ShortcutRow(label: "From search to results", keys: ["↓"], checks: [.leaveSearch]),
            ShortcutRow(label: "Command palette", keys: ["⌘K"], checks: [.menu(.openCommandPalette, "k")]),
        ]),
        ShortcutGroup(title: "Act", rows: [
            ShortcutRow(label: "Archive", keys: ["e"], checks: [.plain(characters: "e", command: .archive)]),
            ShortcutRow(label: "Delete", keys: ["#"], checks: [.plain(characters: "#", command: .trash)]),
            ShortcutRow(
                label: "Reply / reply all / forward", keys: ["r", "a", "f"],
                checks: [
                    .plain(characters: "r", command: .reply), .plain(characters: "a", command: .replyAll),
                    .plain(characters: "f", command: .forward),
                ]),
            ShortcutRow(label: "Compose", keys: ["c"], checks: [.plain(characters: "c", command: .compose)]),
            ShortcutRow(label: "Star", keys: ["s"], checks: [.plain(characters: "s", command: .toggleStar)]),
            ShortcutRow(label: "Select", keys: ["x"], checks: [.plain(characters: "x", command: .toggleSelection)]),
            ShortcutRow(
                label: "Extend selection", keys: ["⇧ j", "⇧ k"],
                checks: [
                    .plain(characters: "J", command: .extendSelectionDown), .plain(characters: "K", command: .extendSelectionUp),
                ]),
            ShortcutRow(label: "Select all", keys: ["⌘A"], checks: [.selectAll]),
            ShortcutRow(label: "Move", keys: ["v"], checks: [.plain(characters: "v", command: .move)]),
            ShortcutRow(label: "Label", keys: ["l"], checks: [.plain(characters: "l", command: .label)]),
            ShortcutRow(
                label: "Mark read / unread", keys: ["⇧ I", "⇧ U"],
                checks: [.plain(characters: "I", command: .markRead), .plain(characters: "U", command: .markUnread)]),
            ShortcutRow(
                label: "Print / print conversation", keys: ["⌘P", "⌥⌘P"],
                checks: [.menu(.print, "p"), .optionMenu(.printConversation, "p")]),
            ShortcutRow(
                label: "Undo", keys: ["z", "⌘Z"], checks: [.plain(characters: "z", command: .undo), .menu(.undo, "z")]),
        ]),
        ShortcutGroup(title: "Write", rows: [
            ShortcutRow(label: "Send", keys: ["⌘ Enter"], checks: [.compose(keyCode: 36, characters: "\r", key: .send)]),
            ShortcutRow(label: "Preview", keys: ["⌘ P"], checks: [.compose(keyCode: 35, characters: "p", key: .togglePreview)]),
            ShortcutRow(label: "Zen mode", keys: ["⌘ ."], checks: [.compose(keyCode: 47, characters: ".", key: .toggleZen)]),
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
        let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
        switch check {
        case .plain(let characters, let command):
            return KeyboardMap.command(characters: characters, hasCommandLikeModifier: false) == command
        case .sequence(let first, let second, let command):
            var sequence: KeySequence = KeySequence()
            let now: Date = Date()
            return sequence.resolve(characters: first, hasCommandLikeModifier: false, now: now) == .pending
                && sequence.resolve(characters: second, hasCommandLikeModifier: false, now: now) == .command(command)
        case .listKey(let key, let command):
            return MessageListKeys.command(for: key) == command
        case .thread(let characters, let key):
            return KeyCommandMonitor.threadKey(characters: characters, modifiers: arrow, isTyping: false) == key
        case .leaveSearch:
            return KeyCommandMonitor.leavesSearch(characters: KeyCommandMonitor.downArrow, modifiers: arrow, isTyping: true)
        case .menu(let command, let key):
            guard let shortcut = command.menuShortcut else {
                return false
            }
            return shortcut.key == key && shortcut.modifiers == .command
        case .optionMenu(let command, let key):
            guard let shortcut = command.menuShortcut else {
                return false
            }
            return shortcut.key == key && shortcut.modifiers == [.option, .command]
        case .tab(let characters, let key):
            return KeyCommandMonitor.tabKey(characters: characters, modifiers: [.command]) == key
        case .compose(let keyCode, let characters, let key):
            return ComposeKey.from(keyCode: keyCode, characters: characters, modifiers: [.command]) == key
        case .selectAll:
            return KeyCommandMonitor.selectsAll(characters: "a", modifiers: [.command], isTyping: false)
        case .resultInTab:
            return KeyCommandMonitor.opensResultInTab(characters: "\r", modifiers: [.command])
        }
    }
}

/// The keys the message list handles itself while it has focus: Up and Down
/// move like `k` and `j`; with Shift they extend the selection.
public enum MessageListKeys {
    /// The command for a key the list receives, with or without Shift.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - shift: Whether Shift is held.
    /// - Returns: The command, or `nil`.
    public static func command(for key: KeyEquivalent, shift: Bool) -> MailCommand? {
        guard shift else {
            return command(for: key)
        }
        switch key {
        case .downArrow:
            return .extendSelectionDown
        case .upArrow:
            return .extendSelectionUp
        default:
            // Deliberate fallback: every other key is left to the system.
            return nil
        }
    }

    /// The command for a key the list receives.
    ///
    /// - Parameter key: The key.
    /// - Returns: `.next` for Down, `.previous` for Up, else `nil`.
    public static func command(for key: KeyEquivalent) -> MailCommand? {
        switch key {
        case .downArrow:
            return .next
        case .upArrow:
            return .previous
        default:
            // Deliberate fallback: every other key is left to the system.
            return nil
        }
    }
}
