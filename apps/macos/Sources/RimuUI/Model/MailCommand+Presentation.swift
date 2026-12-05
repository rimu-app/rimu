import SwiftUI

/// Where a command is listed: its menu and its command palette section.
public enum CommandGroupKind: String, CaseIterable, Sendable {
    /// Acting on mail (Message menu, palette "Actions").
    case message
    /// Moving around (Mailbox menu, palette "Actions").
    case navigation
    /// Writing and printing (File menu, palette "Actions").
    case writing
    /// The app itself (palette "Settings").
    case app
    /// Multiple selection in the list: keys only, in no menu and not in the palette (no design).
    case selection
}

extension MailCommand {
    /// The title in menus and the palette.
    public var title: String {
        switch self {
        case .next: return "Next Conversation"
        case .previous: return "Previous Conversation"
        case .archive: return "Archive"
        case .trash: return "Move to Trash"
        case .toggleStar: return "Star or Unstar"
        case .markUnread: return "Mark as Unread"
        case .markRead: return "Mark as Read"
        case .focusSearch: return "Search"
        case .clearSearch: return "Clear Search"
        case .undo: return "Undo"
        case .sync: return "Receive Mail"
        case .compose: return "New Message"
        case .reply: return "Reply"
        case .replyAll: return "Reply All"
        case .forward: return "Forward"
        case .nextInThread: return "Next Message in Conversation"
        case .previousInThread: return "Previous Message in Conversation"
        case .lastInThread: return "Last Message in Conversation"
        case .firstInThread: return "First Message in Conversation"
        case .openCommandPalette: return "Command Palette"
        case .addAccount: return "Add Account…"
        case .openInNewTab: return "Open in New Tab"
        case .closeTab: return "Close Tab"
        case .openConversation: return "Open Conversation"
        case .goToInbox: return "Go to Inbox"
        case .showActivity: return "Show Activity"
        case .toggleSelection: return "Select"
        case .extendSelectionDown, .extendSelectionUp: return "Extend selection"
        case .selectAll: return "Select all"
        case .move: return "Move"
        case .label: return "Label"
        case .print: return "Print…"
        case .printConversation: return "Print Conversation…"
        }
    }

    /// The icon in the palette.
    public var icon: Icon {
        switch self {
        case .next: return .chevronDown
        case .previous: return .arrowLeft
        case .archive: return .archive
        case .trash: return .trash
        case .toggleStar: return .star
        case .markUnread, .markRead: return .mail
        case .focusSearch, .clearSearch: return .search
        case .undo: return .undo
        case .sync: return .refresh
        case .compose: return .compose
        case .reply: return .reply
        case .replyAll: return .replyAll
        case .forward: return .forward
        case .nextInThread: return .chevronDown
        case .previousInThread: return .chevronRight
        case .lastInThread: return .chevronDown
        case .firstInThread: return .chevronRight
        case .openCommandPalette: return .command
        case .addAccount: return .user
        case .openInNewTab: return .mail
        case .closeTab: return .x
        case .openConversation: return .mail
        case .goToInbox: return .inbox
        case .showActivity: return .refresh
        case .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll: return .check
        case .move: return .folder
        case .label: return .tag
        // The Figma set has no printer; the generic document stands in.
        case .print, .printConversation: return .draft
        }
    }

    /// Where the command is listed.
    public var group: CommandGroupKind {
        switch self {
        case .archive, .trash, .toggleStar, .markUnread, .markRead, .reply, .replyAll, .forward, .undo:
            return .message
        case .next, .previous, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .focusSearch,
            .clearSearch, .sync, .openInNewTab, .closeTab, .openConversation, .goToInbox:
            return .navigation
        case .compose, .print, .printConversation:
            return .writing
        case .openCommandPalette, .addAccount, .showActivity:
            return .app
        case .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label:
            return .selection
        }
    }

    /// The menu key equivalent, only for shortcuts with Command: single-key
    /// shortcuts are handled by the main window so they never take keys from
    /// text fields, and are shown as keycaps instead. Close Tab (`Cmd+W`) is
    /// handled by the main window too, so that on the mailbox tab `Cmd+W`
    /// still closes the window.
    public var menuShortcut: KeyboardShortcut? {
        switch self {
        case .undo: return KeyboardShortcut("z", modifiers: .command)
        case .sync: return KeyboardShortcut("r", modifiers: .command)
        case .compose: return KeyboardShortcut("n", modifiers: .command)
        case .openCommandPalette: return KeyboardShortcut("k", modifiers: .command)
        case .showActivity: return KeyboardShortcut("0", modifiers: [.option, .command])
        case .print: return KeyboardShortcut("p", modifiers: .command)
        case .printConversation: return KeyboardShortcut("p", modifiers: [.option, .command])
        case .toggleSelection, .extendSelectionDown, .extendSelectionUp, .move, .label: return nil
        // ⌘A is taken by the main window's key monitor only while nothing is
        // being typed, so Select All keeps working in text fields.
        case .selectAll: return nil
        case .next, .previous, .archive, .trash, .toggleStar, .markUnread, .markRead, .focusSearch, .clearSearch,
            .reply, .replyAll, .forward, .nextInThread, .previousInThread, .lastInThread, .firstInThread,
            .addAccount, .openInNewTab, .closeTab, .openConversation, .goToInbox:
            return nil
        }
    }

    /// The menu title, with a single-key shortcut appended ("Archive  (E)")
    /// since menus cannot show it as a key equivalent.
    public var menuTitle: String {
        guard menuShortcut == nil, !shortcutLabel.isEmpty else {
            return title
        }
        return "\(title)  (\(shortcutLabel))"
    }
}
