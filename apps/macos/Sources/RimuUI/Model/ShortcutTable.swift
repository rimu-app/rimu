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
    case compose(
        keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [.command], key: ComposeKey)
    /// `Cmd+A` in the main window while nothing is typed (`KeyCommandMonitor.selectsAll`).
    case selectAll
    /// `Cmd+Return` on a selected search result (`KeyCommandMonitor.opensResultInTab`).
    case resultInTab
    /// A chord of the Apple Mail or Outlook preset (`Keymap`).
    case chord(KeyChord, command: MailCommand, preset: KeymapPreset)
    /// An arrow key with Shift in the message list (`MessageListKeys`).
    case listShiftKey(KeyEquivalent, command: MailCommand)
    /// The Send key of the compose window in a preset (`ComposeKey.from`).
    case send(preset: KeymapPreset)
    /// Keys of Vim mode and what they do to a text with the cursor as `|` (`VimEngine`).
    case vim(keys: String, before: String, after: String, mode: VimMode = .normal)
    /// Vim mode's undo or redo, which the text view carries out.
    case vimHistory(keys: String, isRedo: Bool)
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

/// The Settings shortcut table of each preset, as the Figma "Shortcut
/// presets" frames (383:45538 Gmail, 383:45806 Apple Mail, 383:46040
/// Outlook) have it. A row is listed only where the preset has a key for
/// it. `isBound` checks every row against the real key handling, so the
/// table cannot drift from it.
public enum ShortcutTable {
    /// The groups of a preset, in order.
    ///
    /// - Parameter preset: The preset.
    /// - Returns: Navigate, Act and Write with the preset's rows.
    public static func groups(for preset: KeymapPreset) -> [ShortcutGroup] {
        switch preset {
        case .gmail: return groups
        case .appleMail, .outlook: return chordGroups(preset)
        }
    }

    /// A row whose keys are the preset's chords for some commands, in order.
    ///
    /// - Parameters:
    ///   - label: The row's label.
    ///   - commands: The commands; one without a key in the preset adds nothing.
    ///   - preset: The preset.
    ///   - keys: Key caps shown before the chords.
    ///   - checks: The bindings behind those key caps.
    /// - Returns: The row.
    private static func chordRow(
        _ label: String, _ commands: [MailCommand], _ preset: KeymapPreset, keys: [String] = [], checks: [ShortcutCheck] = []
    ) -> ShortcutRow {
        let bound: [(KeyChord, MailCommand)] = commands.flatMap { command in
            Keymap.chords(for: command, in: preset).map { ($0, command) }
        }
        return ShortcutRow(
            label: label, keys: keys + bound.map(\.0.label),
            checks: checks + bound.map { .chord($0.0, command: $0.1, preset: preset) })
    }

    /// The table of a preset without single keys (Apple Mail, Outlook).
    ///
    /// - Parameter preset: The preset.
    /// - Returns: Its groups.
    private static func chordGroups(_ preset: KeymapPreset) -> [ShortcutGroup] {
        [
            ShortcutGroup(title: "Navigate", rows: [
                chordRow(
                    "Next / previous conversation", [.next, .previous], preset, keys: ["↓", "↑"],
                    checks: [.listKey(.downArrow, command: .next), .listKey(.upArrow, command: .previous)]),
                ShortcutRow(
                    label: "Expand / collapse conversation", keys: ["→", "←"],
                    checks: [.thread(characters: "\u{F703}", key: .expand), .thread(characters: "\u{F702}", key: .collapse)]),
                chordRow("Open in a new window", [.openInNewWindow], preset),
                ShortcutRow(label: "Open in a new tab", keys: ["⌘ Enter"], checks: [.resultInTab]),
                ShortcutRow(
                    label: "Switch tab", keys: ["⌘1–9"],
                    checks: [.tab(characters: "1", key: .select(1)), .tab(characters: "9", key: .select(9))]),
                ShortcutRow(label: "Close tab", keys: ["⌘W"], checks: [.tab(characters: "w", key: .close)]),
                chordRow("Receive mail", [.sync], preset),
                chordRow("Search", [.focusSearch], preset),
                ShortcutRow(label: "From search to results", keys: ["↓"], checks: [.leaveSearch]),
                chordRow("Save search", [.saveSearch], preset),
                chordRow("Find in message", [.findInMessage], preset),
                chordRow("Command palette", [.openCommandPalette], preset),
            ]),
            ShortcutGroup(title: "Act", rows: [
                chordRow("Archive", [.archive], preset),
                chordRow("Delete", [.trash], preset),
                chordRow("Move to Spam / Not Spam", [.spam], preset),
                chordRow("Snooze / Unsnooze", [.snooze], preset),
                chordRow("Reply / reply all / forward", [.reply, .replyAll, .forward], preset),
                chordRow("Compose", [.compose], preset),
                chordRow("Star", [.toggleStar], preset),
                ShortcutRow(
                    label: "Extend selection", keys: ["⇧ ↓", "⇧ ↑"],
                    checks: [
                        .listShiftKey(.downArrow, command: .extendSelectionDown),
                        .listShiftKey(.upArrow, command: .extendSelectionUp),
                    ]),
                ShortcutRow(label: "Select all", keys: ["⌘A"], checks: [.selectAll]),
                chordRow("Move", [.move], preset),
                chordRow("Mark read / unread", [.toggleRead, .markRead, .markUnread], preset),
                chordRow("Print / print conversation", [.print, .printConversation], preset),
                chordRow(copyMarkdownLabel, [.copyMessageMarkdown, .copyConversationMarkdown], preset),
                chordRow("Save message", [.saveMessage], preset),
                chordRow("Show headers / raw message", [.showHeaders, .showRawMessage], preset),
                chordRow("Undo", [.undo], preset),
            ]),
            ShortcutGroup(title: "Write", rows: [
                ShortcutRow(label: "Send", keys: [ComposeKey.sendLabel(in: preset)], checks: [.send(preset: preset)]),
                ShortcutRow(label: "Preview", keys: ["⌘ P"], checks: [.compose(keyCode: 35, characters: "p", key: .togglePreview)]),
                encryptRow,
                ShortcutRow(label: "Zen mode", keys: ["⌘ ."], checks: [.compose(keyCode: 47, characters: ".", key: .toggleZen)]),
            ]),
        ]
    }

    /// The label of the two copy commands' row, the same in every preset.
    private static let copyMarkdownLabel: String = "Copy message / conversation as Markdown"

    /// The row of the lock's keys, the same in every preset.
    private static let encryptRow: ShortcutRow = ShortcutRow(
        label: "Encrypt", keys: ["⌥⌘E"],
        checks: [.compose(keyCode: 14, characters: "e", modifiers: [.command, .option], key: .toggleEncryption)])

    /// The Gmail groups, in order.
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
            ShortcutRow(label: "Receive mail", keys: ["⌘R"], checks: [.menu(.sync, "r")]),
            ShortcutRow(label: "Search", keys: ["/"], checks: [.plain(characters: "/", command: .focusSearch)]),
            ShortcutRow(label: "From search to results", keys: ["↓"], checks: [.leaveSearch]),
            ShortcutRow(label: "Save search", keys: ["⌘S"], checks: [.menu(.saveSearch, "s")]),
            ShortcutRow(label: "Find in message", keys: ["⌘F"], checks: [.menu(.findInMessage, "f")]),
            ShortcutRow(label: "Command palette", keys: ["⌘K"], checks: [.menu(.openCommandPalette, "k")]),
        ]),
        ShortcutGroup(title: "Act", rows: [
            ShortcutRow(label: "Archive", keys: ["e"], checks: [.plain(characters: "e", command: .archive)]),
            ShortcutRow(label: "Delete", keys: ["#"], checks: [.plain(characters: "#", command: .trash)]),
            ShortcutRow(label: "Move to Spam / Not Spam", keys: ["!"], checks: [.plain(characters: "!", command: .spam)]),
            ShortcutRow(label: "Snooze / Unsnooze", keys: ["b"], checks: [.plain(characters: "b", command: .snooze)]),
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
            chordRow(copyMarkdownLabel, [.copyMessageMarkdown, .copyConversationMarkdown], .gmail),
            chordRow("Save message", [.saveMessage], .gmail),
            chordRow("Show headers / raw message", [.showHeaders, .showRawMessage], .gmail),
            ShortcutRow(
                label: "Undo", keys: ["z", "⌘Z"], checks: [.plain(characters: "z", command: .undo), .menu(.undo, "z")]),
        ]),
        ShortcutGroup(title: "Write", rows: [
            ShortcutRow(label: "Send", keys: ["⌘ Enter"], checks: [.compose(keyCode: 36, characters: "\r", key: .send)]),
            ShortcutRow(label: "Preview", keys: ["⌘ P"], checks: [.compose(keyCode: 35, characters: "p", key: .togglePreview)]),
            encryptRow,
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
        case .compose(let keyCode, let characters, let modifiers, let key):
            return ComposeKey.from(keyCode: keyCode, characters: characters, modifiers: modifiers) == key
        case .selectAll:
            return KeyCommandMonitor.selectsAll(characters: "a", modifiers: [.command], isTyping: false)
        case .resultInTab:
            return KeyCommandMonitor.opensResultInTab(characters: "\r", modifiers: [.command])
        case .chord(let chord, let command, let preset):
            guard Keymap.command(for: chord, in: preset) == command else {
                return false
            }
            // Either a mail window takes the press, or it is one of the menu's own key equivalents.
            let inWindow: Bool = Keymap.windowCommand(
                characters: chord.key, flags: chord.flags, isTyping: false, preset: preset) == command
            return inWindow || (chord.menuShortcut != nil && command.menuShortcut(in: preset) == chord.menuShortcut)
        case .listShiftKey(let key, let command):
            return MessageListKeys.command(for: key, shift: true) == command
        case .vim(let keys, let before, let after, let mode):
            return vimHolds(keys: keys, before: before, after: after, mode: mode)
        case .vimHistory(let keys, let isRedo):
            return vimHistoryHolds(keys: keys, isRedo: isRedo)
        case .send(let preset):
            switch preset {
            case .gmail, .outlook:
                return ComposeKey.from(keyCode: 36, characters: "\r", modifiers: [.command], preset: preset) == .send
            case .appleMail:
                return ComposeKey.from(keyCode: 2, characters: "d", modifiers: [.shift, .command], preset: preset) == .send
            }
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
