import Foundation
import RimuCore

/// Message windows: conversations opened in windows of their own
/// (a double-click on a list row), and what the window with the keyboard
/// means for actions, replies and reading.
extension AppModel {
    /// Shown instead of running a command that needs the main window while a
    /// message window has the keyboard.
    public static let notInMessageWindow: String = "Not in a message window"

    /// The conversation shown outside the mailbox tab that commands act on:
    /// the message window with the keyboard, else the shown mail tab; `nil`
    /// when the mailbox tab's list and reading pane are in charge.
    var detached: MailTab? {
        WindowPlace.left == nil ? messageWindows.focused ?? tabs.active : frontTab
    }

    /// Every conversation open in its own reader: the mail tabs, then the message windows.
    var conversationTabs: [MailTab] {
        tabs.tabs + messageWindows.windows
    }

    /// Close a conversation's tab or window (it was archived, trashed, or its account removed).
    /// What comes in front then was not chosen (`UserChoices`).
    ///
    /// - Parameter tab: The conversation.
    func closeDetached(_ tab: MailTab) {
        if messageWindows.contains(tab) {
            messageWindows.close(tab)
        } else {
            tabs.close(tab, isChoice: false)
        }
    }

    /// Open a list row's conversation in a window of its own (a
    /// double-click), or bring forward the window that already shows that
    /// conversation. The window shows what a mail tab would: a conversation
    /// row expands the first unread, else the newest; a search hit opens its
    /// conversation with the hit expanded. Expanded messages are marked read.
    ///
    /// - Parameter rowID: The list row.
    public func openInWindow(_ rowID: UInt64) async {
        if let opened = rowToOpen(rowID) {
            await openInWindow(opened)
        }
    }

    /// Carry out `openInWindow` for a row taken with the click, which can
    /// have left the list by now.
    ///
    /// - Parameter opened: The row.
    func openInWindow(_ opened: OpenedRow) async {
        let row: MessageRow = opened.row
        noteChoice(.front)
        if let existing = messageWindows.window(forThread: row.threadId) {
            messageWindows.requestWindow(existing.id)
            await openAgain(existing, from: row, expanding: opened.hit, highlight: highlight(of: opened))
            runningTurn?.arrive()
            return
        }
        notice = nil
        let window: MailTab = MailTab(
            row: row, service: service, shownQuotes: { [general] in general.shownQuotes },
            translationTarget: { [translation] in translation.target },
            alwaysTranslated: { [translation] in translation.settings.alwaysLanguages },
            simplifies: { [simplified] in simplified.isSimplified($0) })
        messageWindows.open(window)
        await markExpandedRead(
            await window.load(row, expanding: opened.hit, highlight: highlight(of: opened)), in: window.reader)
        // A mark given right after comes after the one it got by being opened.
        runningTurn?.arrive()
    }

    /// Whether a command can run while a message window has the keyboard:
    /// those that act on its conversation or need no window, but not the
    /// ones that drive the main window's list, search, tabs or overlays.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when it runs there.
    static func runsInMessageWindow(_ command: MailCommand) -> Bool {
        switch command {
        case .archive, .trash, .spam, .toggleStar, .markUnread, .markRead, .toggleRead, .nextInThread,
            .previousInThread, .lastInThread, .firstInThread, .undo, .sync, .compose, .reply, .replyAll, .forward, .addAccount,
            .showActivity, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders, .showRawMessage,
            .saveAllAttachments, .findInMessage, .findNextMatch, .findPreviousMatch:
            return true
        case .next, .previous, .snooze, .focusSearch, .clearSearch, .openCommandPalette, .openInNewTab, .openInNewWindow, .closeTab,
            .openConversation, .goToInbox, .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll,
            .move, .label, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments:
            return false
        }
    }
}
