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
    /// Move the selected conversations to another mailbox (`v`).
    case move
    /// Add or remove a Gmail label on the selected conversations (`l`).
    case label
    /// Print one message: the one a reply would answer (`Cmd+P`).
    case print
    /// Print every message of the open conversation (`Option+Cmd+P`).
    case printConversation

    /// The shortcut as shown to the user.
    public var shortcutLabel: String {
        switch self {
        case .next: return "J"
        case .previous: return "K"
        case .archive: return "E"
        case .trash: return "#"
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
        }
    }
}
