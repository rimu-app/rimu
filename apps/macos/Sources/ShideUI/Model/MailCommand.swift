/// A user command, independent of how it was triggered (key, menu, button).
///
/// A seam for the future command palette: it lists these with their shortcuts.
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
        }
    }

    /// Whether the command acts on the open message through its mailbox, and so
    /// is unavailable for search results (which have no mailbox context yet).
    public var needsMailboxContext: Bool {
        switch self {
        case .archive, .trash, .toggleStar, .markUnread, .markRead:
            return true
        case .next, .previous, .focusSearch, .clearSearch, .undo, .sync:
            return false
        }
    }
}
