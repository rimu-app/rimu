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
    /// Multiple selection in the list and stepping through matches: mostly keys only, not in the palette.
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
        case .spam: return "Move to Spam"
        case .snooze: return "Snooze"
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
        case .copyMessageMarkdown: return "Copy Message as Markdown"
        case .copyConversationMarkdown: return "Copy Conversation as Markdown"
        case .toggleRead: return "Mark as Read or Unread"
        case .openInNewWindow: return "Open in New Window"
        case .saveSearch: return "Save Search"
        case .filterUnread: return "Show Unread Only"
        case .filterStarred: return "Show Starred Only"
        case .filterAttachments: return "Show Mail with Attachments Only"
        case .saveMessage: return "Save Message…"
        case .saveAllAttachments: return "Save All Attachments…"
        case .showHeaders: return "Show Headers"
        case .showRawMessage: return "Show Raw Message"
        case .findInMessage: return "Find in Message"
        case .findNextMatch: return "Find Next"
        case .findPreviousMatch: return "Find Previous"
        }
    }

    /// The icon in the palette.
    public var icon: Icon {
        switch self {
        case .next: return .chevronDown
        case .previous: return .arrowLeft
        case .archive: return .archive
        case .trash: return .trash
        case .spam: return .spam
        case .snooze: return .clock
        case .toggleStar: return .star
        case .markUnread, .markRead, .toggleRead: return .mail
        case .focusSearch, .clearSearch, .saveSearch, .findInMessage, .findNextMatch, .findPreviousMatch: return .search
        case .filterUnread: return .mail
        case .filterStarred: return .star
        case .filterAttachments: return .paperclip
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
        case .openInNewTab, .openInNewWindow: return .mail
        case .closeTab: return .x
        case .openConversation: return .mail
        case .goToInbox: return .inbox
        case .showActivity: return .refresh
        case .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll: return .check
        case .move: return .folder
        case .label: return .tag
        // The Figma set has no printer; the generic document stands in.
        case .print, .printConversation: return .draft
        case .copyMessageMarkdown, .copyConversationMarkdown: return .markdown
        // Nor one for a saved file or a message's source: the same document.
        case .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments: return .draft
        }
    }

    /// Where the command is listed.
    public var group: CommandGroupKind {
        switch self {
        case .archive, .trash, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .markRead, .reply, .replyAll, .forward,
            .undo:
            return .message
        case .next, .previous, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .focusSearch,
            .clearSearch, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .sync, .openInNewTab, .openInNewWindow, .closeTab, .openConversation,
            .goToInbox:
            return .navigation
        case .compose, .print, .printConversation, .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments,
            // Listed in the Edit menu, where a Mac app has them.
            .findInMessage:
            return .writing
        case .openCommandPalette, .addAccount, .showActivity:
            return .app
        // The read toggle has a key only with the Apple Mail keys; menus and the palette keep Mark as Read / Unread.
        case .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll, .toggleRead,
            // About the open find bar, which the palette would take the keyboard from: the Edit menu has them.
            .findNextMatch, .findPreviousMatch:
            return .selection
        }
    }

    /// The menu key equivalent with the Gmail keys (see `menuShortcut(in:)`).
    public var menuShortcut: KeyboardShortcut? {
        menuShortcut(in: .gmail)
    }

    /// The menu key equivalent in a preset: the command's first menu-safe
    /// chord (Command with a letter or digit). Single keys, Delete and
    /// Control keys are handled by the mail windows instead, so they never
    /// take keys from text fields, and are shown in the item titles. Close
    /// Tab (`⌘W`) and Select All (`⌘A`) are handled by the main window too,
    /// so `⌘W` still closes the window on the mailbox tab and `⌘A` keeps
    /// working in text fields.
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The key equivalent, or `nil`.
    public func menuShortcut(in preset: KeymapPreset) -> KeyboardShortcut? {
        Keymap.chords(for: self, in: preset).lazy.compactMap(\.menuShortcut).first
    }

    /// The menu title with the Gmail keys (see `menuTitle(in:)`).
    public var menuTitle: String {
        menuTitle(in: .gmail)
    }

    /// The menu title in a preset, with a shortcut that is not a key
    /// equivalent appended ("Archive  (E)", "Archive  (⌃E)").
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The title.
    public func menuTitle(in preset: KeymapPreset) -> String {
        menuTitle(in: preset, title: title)
    }

    /// The menu title in a preset for a command whose wording follows the
    /// state ("Not Spam" for the Spam command in a Spam folder), with a
    /// shortcut that is not a key equivalent appended.
    ///
    /// - Parameters:
    ///   - preset: The preset in use.
    ///   - title: The wording now.
    /// - Returns: The title.
    public func menuTitle(in preset: KeymapPreset, title: String) -> String {
        let label: String = shortcutLabel(in: preset)
        guard menuShortcut(in: preset) == nil, !label.isEmpty else {
            return title
        }
        return "\(title)  (\(label))"
    }
}
