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
    /// Sync all accounts now (`Cmd+R`).
    case sync
    /// Write a new message (`c`).
    case compose
    /// Reply to the open message (`r`).
    case reply
    /// Reply to everyone on the open message (`a`).
    case replyAll
    /// Forward the open message (`f`); not built yet.
    case forward
    /// Open the next message of the conversation (`n`).
    case nextInThread
    /// Open the previous message of the conversation (`p`).
    case previousInThread
    /// Open the command palette (`Cmd+K`).
    case openCommandPalette
    /// Add an account (onboarding).
    case addAccount
    /// Open the selected message in a new tab (`Shift+O`, or Cmd-click a row).
    case openInNewTab
    /// Show or hide the thread panel of a mail tab (`;`).
    case toggleThreadPanel
    /// Close the shown mail tab (`Cmd+W`).
    case closeTab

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
        case .openCommandPalette: return "⌘K"
        case .addAccount: return ""
        case .openInNewTab: return "⇧O"
        case .toggleThreadPanel: return ";"
        case .closeTab: return "⌘W"
        }
    }
}
