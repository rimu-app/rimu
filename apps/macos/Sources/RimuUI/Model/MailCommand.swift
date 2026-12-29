/// A user command, independent of how it was triggered (key, menu, button,
/// command palette).
///
/// The single source for every way a command is offered: its title, icon,
/// shortcut, menu and palette section live here (see `MailCommand+Presentation`),
/// so menus, key handling and the palette cannot drift apart.
public enum MailCommand: CaseIterable, Equatable, Sendable {
    /// Open the next message (`j`).
    case next
    /// Open the previous message (`k`).
    case previous
    /// Archive the open message (`e`).
    case archive
    /// Move the open message to Trash (`#`).
    case trash
    /// Move the open message to Spam, or out of it to the Inbox when it is
    /// in a Spam folder, where the command reads "Not Spam" (`!`).
    case spam
    /// Hide the conversation until a chosen time ("Snooze"), or bring a
    /// snoozed one back at once ("Unsnooze" in Snoozed).
    case snooze
    /// Move the selected conversations to another mailbox (`v`).
    case move
    /// Add or remove a Gmail label on the selected conversations (`l`).
    case label
    /// Star or unstar the open message (`s`).
    case toggleStar
    /// Mark the open message unread (`Shift+U`).
    case markUnread
    /// Mark the open message read (`Shift+I`).
    case markRead
    /// Focus the search field (`/`).
    case focusSearch
    /// Clear the search and return to the mailbox (`Esc`).
    case clearSearch
    /// Undo the last action (`Cmd+Z`).
    case undo
    /// Receive mail for all accounts now: reconnect at once and sync (`Cmd+R`).
    case sync
    /// Write a new message (`c`).
    case compose
    /// Reply to the open message (`r`).
    case reply
    /// Reply to everyone on the open message (`a`).
    case replyAll
    /// Forward the open message (`f`).
    case forward
    /// Open the next message of the conversation (`n`).
    case nextInThread
    /// Open the previous message of the conversation (`p`).
    case previousInThread
    /// Jump to the last message of the conversation (`Shift+N`).
    case lastInThread
    /// Jump to the first message of the conversation (`Shift+P`).
    case firstInThread
    /// Open the command palette (`Cmd+K`).
    case openCommandPalette
    /// Add an account (onboarding).
    case addAccount
    /// Open the selected conversation in a new tab (`Shift+O`).
    case openInNewTab
    /// Close the shown mail tab (`Cmd+W`).
    case closeTab
    /// Open the selected conversation in the reading pane (`o`).
    case openConversation
    /// Show All inboxes in the mailbox tab (`g` then `i`).
    case goToInbox
    /// Open the Activity window, or bring it to the front (`Option+Cmd+0`).
    case showActivity
    /// Toggle the cursor row in or out of the selection (`x`).
    case toggleSelection
    /// Move the cursor down and extend the selection (`Shift+J`, `Shift+Down`).
    case extendSelectionDown
    /// Move the cursor up and extend the selection (`Shift+K`, `Shift+Up`).
    case extendSelectionUp
    /// Select every conversation of the list (`Cmd+A`).
    case selectAll
    /// Print one message: the one a reply would answer (`Cmd+P`).
    case print
    /// Print every message of the open conversation (`Option+Cmd+P`).
    case printConversation
    /// Copy one message to the clipboard as Markdown: the one a reply would answer (`Shift+Cmd+C`).
    case copyMessageMarkdown
    /// Copy every message of the open conversation as Markdown (`Option+Cmd+C`).
    case copyConversationMarkdown
    /// Mark the open message read when it is unread, unread when it is read
    /// (Apple Mail's `Shift+Cmd+U`; no Gmail key).
    case toggleRead
    /// Open the selected conversation in a window of its own (`Cmd+O` with
    /// the Apple Mail and Outlook keys; a double-click everywhere).
    case openInNewWindow
    /// Save the search on screen under a name, in the sidebar (`Cmd+S`).
    case saveSearch
    /// Save one message as an .eml file: the one a reply would answer (`Shift+Cmd+S`).
    case saveMessage
    /// Show that message's headers in a window of its own (`Shift+Cmd+H`).
    case showHeaders
    /// Show that message as it was delivered in a window of its own (`Option+Cmd+U`).
    case showRawMessage
    /// Save every attachment of that message into a folder (no key).
    case saveAllAttachments
    /// Show only unread conversations in the mailbox list, or all again (no key).
    case filterUnread
    /// Show only starred conversations in the mailbox list, or all again (no key).
    case filterStarred
    /// Show only conversations with attachments in the mailbox list, or all again (no key).
    case filterAttachments
    /// Show the bar that finds words in the open messages (`Cmd+F`).
    case findInMessage
    /// Go to the next match of those words (`Cmd+G`).
    case findNextMatch
    /// Go to the previous match (`Shift+Cmd+G`).
    case findPreviousMatch

    /// The shortcut as shown to the user with the Gmail keys (see `shortcutLabel(in:)`).
    public var shortcutLabel: String {
        switch self {
        case .next: return "J"
        case .previous: return "K"
        case .archive: return "E"
        case .trash: return "#"
        case .spam: return "!"
        case .snooze: return "B"
        case .toggleStar: return "S"
        case .markUnread: return "⇧U"
        case .markRead: return "⇧I"
        case .focusSearch: return "/"
        case .clearSearch: return "Esc"
        case .undo: return "⌘Z"
        case .sync: return "⌘R"
        case .compose: return "C"
        case .reply: return "R"
        case .replyAll: return "A"
        case .forward: return "F"
        case .nextInThread: return "N"
        case .previousInThread: return "P"
        case .lastInThread: return "⇧N"
        case .firstInThread: return "⇧P"
        case .openCommandPalette: return "⌘K"
        case .addAccount: return ""
        case .openInNewTab: return "⇧O"
        case .closeTab: return "⌘W"
        case .openConversation: return "O"
        case .goToInbox: return "G I"
        case .showActivity: return "⌥⌘0"
        case .toggleSelection: return "X"
        case .extendSelectionDown: return "⇧J"
        case .extendSelectionUp: return "⇧K"
        case .selectAll: return "⌘A"
        case .move: return "V"
        case .label: return "L"
        case .print: return "⌘P"
        case .printConversation: return "⌥⌘P"
        case .copyMessageMarkdown: return "⇧⌘C"
        case .copyConversationMarkdown: return "⌥⌘C"
        case .saveSearch: return "⌘S"
        case .saveMessage: return "⇧⌘S"
        case .showHeaders: return "⇧⌘H"
        case .showRawMessage: return "⌥⌘U"
        case .findInMessage: return "⌘F"
        case .findNextMatch: return "⌘G"
        case .findPreviousMatch: return "⇧⌘G"
        case .toggleRead, .openInNewWindow, .saveAllAttachments, .filterUnread, .filterStarred, .filterAttachments:
            return ""
        }
    }

    /// The key cap next to a button for the command: Gmail's single keys in
    /// lower case ("e", "r"), the other presets' chords as they are ("⌘R").
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The key cap text, empty when the command has no key there.
    public func keycap(in preset: KeymapPreset) -> String {
        switch preset {
        case .gmail: return shortcutLabel.lowercased()
        case .appleMail, .outlook: return shortcutLabel(in: preset)
        }
    }

    /// The shortcut as shown to the user in a preset: Gmail's label, or the
    /// preset's first chord; Esc, `⌘W` and `⌘A` are the same in every preset.
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The label, empty when the command has no key there.
    public func shortcutLabel(in preset: KeymapPreset) -> String {
        switch preset {
        case .gmail:
            return shortcutLabel
        case .appleMail, .outlook:
            break
        }
        if let chord = Keymap.chords(for: self, in: preset).first {
            return chord.label
        }
        switch self {
        case .clearSearch, .closeTab, .selectAll:
            return shortcutLabel
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .focusSearch, .undo,
            .sync, .compose, .reply, .replyAll, .forward, .nextInThread, .previousInThread, .lastInThread, .firstInThread,
            .openCommandPalette, .addAccount, .openInNewTab, .openConversation, .goToInbox, .showActivity,
            .toggleSelection, .extendSelectionDown, .extendSelectionUp, .move, .label, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .toggleRead, .openInNewWindow, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .saveMessage, .showHeaders, .showRawMessage,
            .saveAllAttachments, .findInMessage, .findNextMatch, .findPreviousMatch:
            return ""
        }
    }
}
