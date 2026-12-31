import AppKit
import SwiftUI

/// The modifier shortcuts of each preset, and how a key press in the main
/// window resolves under the Apple Mail and Outlook presets.
///
/// Gmail's single keys (`j`, `e`, `g i`) stay in `KeyboardMap` and
/// `KeySequence`; here Gmail has only its shortcuts with Command, which
/// are menu key equivalents. The Apple Mail keys are those of Mail's own
/// menus (macOS 27); the Outlook keys are from Microsoft's "Keyboard
/// shortcuts in Outlook for Mac".
public enum Keymap {
    /// The chords bound to a command in a preset, the one shown first.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - preset: The preset.
    /// - Returns: The chords; empty when the preset has no such key.
    public static func chords(for command: MailCommand, in preset: KeymapPreset) -> [KeyChord] {
        switch preset {
        case .gmail: return gmailChords(command)
        case .appleMail: return appleMailChords(command)
        case .outlook: return outlookChords(command)
        }
    }

    /// The command a chord stands for in a preset.
    ///
    /// - Parameters:
    ///   - chord: The chord.
    ///   - preset: The preset.
    /// - Returns: The command, or `nil` when the chord is not bound.
    public static func command(for chord: KeyChord, in preset: KeymapPreset) -> MailCommand? {
        MailCommand.allCases.first { chords(for: $0, in: preset).contains(chord) }
    }

    /// The command for a chord pressed in a mail window. Gmail's single
    /// keys and its `g i` are resolved by `KeySequence` afterwards.
    ///
    /// With the Apple Mail and Outlook keys Esc clears the search. A chord
    /// every preset binds the same way is left to its menu item (so `⌘Z`
    /// keeps undoing typed text); the others are taken here, so they act
    /// at once after a change of preset, whatever the menu bar still
    /// holds. While text is edited only menu-safe chords act; Delete and
    /// Control keys edit.
    ///
    /// - Parameters:
    ///   - characters: The event's characters ignoring modifiers.
    ///   - flags: The device-independent modifier flags.
    ///   - isTyping: Whether a text view has the keyboard.
    ///   - preset: The preset in use.
    /// - Returns: The command, or `nil` to let the press through.
    public static func windowCommand(
        characters: String, flags: NSEvent.ModifierFlags, isTyping: Bool, preset: KeymapPreset
    ) -> MailCommand? {
        switch preset {
        case .gmail:
            break
        case .appleMail, .outlook:
            if characters == KeyboardMap.escape, flags.isDisjoint(with: [.command, .control, .option, .shift]) {
                return .clearSearch
            }
        }
        guard let chord = KeyChord(characters: characters, flags: flags), let command = command(for: chord, in: preset)
        else {
            return nil
        }
        if KeymapPreset.allCases.allSatisfy({ chords(for: command, in: $0).contains(chord) }) {
            return nil
        }
        if isTyping && !chord.isMenuSafe {
            return nil
        }
        return command
    }

    /// A chord with Command.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - extra: Modifiers besides Command.
    /// - Returns: The chord.
    private static func command(_ key: String, _ extra: KeyChord.Modifiers = []) -> KeyChord {
        KeyChord(key: key, modifiers: extra.union(.command))
    }

    /// Gmail's shortcuts with Command (its menu key equivalents).
    ///
    /// - Parameter command: The command.
    /// - Returns: Its chords.
    private static func gmailChords(_ command: MailCommand) -> [KeyChord] {
        switch command {
        case .undo: return [self.command("z")]
        case .sync: return [self.command("r")]
        case .compose: return [self.command("n")]
        case .openCommandPalette: return [self.command("k")]
        case .showActivity: return [self.command("0", .option)]
        case .print: return [self.command("p")]
        case .printConversation: return [self.command("p", .option)]
        case .copyMessageMarkdown: return [self.command("c", .shift)]
        case .copyConversationMarkdown: return [self.command("c", .option)]
        case .saveSearch: return [self.command("s")]
        case .saveMessage: return [self.command("s", .shift)]
        case .showHeaders: return [self.command("h", .shift)]
        case .showRawMessage: return [self.command("u", .option)]
        case .findInMessage: return [self.command("f")]
        case .findNextMatch: return [self.command("g")]
        case .findPreviousMatch: return [self.command("g", .shift)]
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead,
            .focusSearch, .clearSearch, .reply, .replyAll, .forward, .nextInThread, .previousInThread, .lastInThread, .firstInThread,
            .addAccount, .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .saveAllAttachments,
            .filterUnread, .filterStarred, .filterAttachments:
            return []
        }
    }

    /// The Apple Mail keys.
    ///
    /// - Parameter command: The command.
    /// - Returns: Its chords.
    private static func appleMailChords(_ command: MailCommand) -> [KeyChord] {
        switch command {
        case .reply: return [self.command("r")]
        case .replyAll: return [self.command("r", .shift)]
        case .forward: return [self.command("f", .shift)]
        case .compose: return [self.command("n")]
        case .archive: return [self.command("a", .control)]
        case .trash: return [KeyChord(key: KeyChord.deleteKey), self.command(KeyChord.deleteKey)]
        // Mail's "Move to Junk"; the same key says "Not Junk" in the Junk mailbox.
        case .spam: return [self.command("j", .shift)]
        // Neither app has a key for it; Control-B follows the Gmail keys' "b".
        case .snooze: return [KeyChord(key: "b", modifiers: .control)]
        case .toggleStar: return [self.command("l", .shift)]
        case .toggleRead: return [self.command("u", .shift)]
        // Mail has no "Move to…" key; this is its "Move to Predicted Mailbox".
        case .move: return [self.command("m", .control)]
        case .focusSearch: return [self.command("f", .option)]
        case .sync: return [self.command("n", .shift)]
        case .openInNewWindow: return [self.command("o")]
        case .undo, .openCommandPalette, .showActivity, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .saveMessage, .saveAllAttachments,
            .showHeaders, .showRawMessage, .findInMessage, .findNextMatch, .findPreviousMatch:
            return gmailChords(command)
        case .next, .previous, .markUnread, .markRead, .clearSearch, .nextInThread, .previousInThread, .lastInThread,
            .firstInThread, .addAccount, .openInNewTab, .closeTab, .openConversation, .goToInbox, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .label:
            return []
        }
    }

    /// The Outlook for Mac keys.
    ///
    /// - Parameter command: The command.
    /// - Returns: Its chords.
    private static func outlookChords(_ command: MailCommand) -> [KeyChord] {
        switch command {
        case .next: return [KeyChord(key: "]", modifiers: .control)]
        case .previous: return [KeyChord(key: "[", modifiers: .control)]
        case .reply: return [self.command("r")]
        case .replyAll: return [self.command("r", .shift)]
        case .forward: return [self.command("j")]
        case .compose: return [self.command("n")]
        case .archive: return [KeyChord(key: "e", modifiers: .control)]
        case .trash: return [KeyChord(key: KeyChord.deleteKey), self.command(KeyChord.deleteKey)]
        // Outlook's "Mark as Junk".
        case .spam: return [self.command("j", .shift)]
        // Neither app has a key for it; Control-B follows the Gmail keys' "b".
        case .snooze: return [KeyChord(key: "b", modifiers: .control)]
        // Outlook has no plain flag toggle; this is its "flag with no due date".
        case .toggleStar: return [KeyChord(key: "5", modifiers: .control)]
        case .markRead: return [self.command("t")]
        case .markUnread: return [self.command("t", .shift)]
        case .move: return [self.command("m", .shift)]
        case .focusSearch: return [self.command("f", .option)]
        case .sync: return [self.command("k", .control)]
        case .openInNewWindow: return [self.command("o")]
        case .undo, .openCommandPalette, .showActivity, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .saveMessage, .saveAllAttachments,
            .showHeaders, .showRawMessage, .findInMessage, .findNextMatch, .findPreviousMatch:
            return gmailChords(command)
        case .toggleRead, .clearSearch, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .addAccount,
            .openInNewTab, .closeTab, .openConversation, .goToInbox, .toggleSelection, .extendSelectionDown,
            .extendSelectionUp, .selectAll, .label:
            return []
        }
    }
}
