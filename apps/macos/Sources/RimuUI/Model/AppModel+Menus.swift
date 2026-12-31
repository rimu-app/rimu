import Foundation

/// The menu bar's commands. The menus stay in reach of every window, so
/// what they run depends on the window in front.
extension AppModel {
    /// Whether a command works from the menus while a compose window has the
    /// keyboard. Those about a conversation, the list or the main window's
    /// search and tabs do not: they would act on mail nobody looks at.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for commands that need no mail in front.
    static func runsInComposeWindow(_ command: MailCommand) -> Bool {
        switch command {
        case .compose, .sync, .addAccount, .openCommandPalette, .showActivity:
            return true
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead,
            .focusSearch, .clearSearch, .undo, .reply, .replyAll, .forward, .nextInThread, .previousInThread,
            .lastInThread, .firstInThread, .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox,
            .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print,
            .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch, .saveMessage, .saveAllAttachments, .showHeaders, .showRawMessage,
            .filterUnread, .filterStarred, .filterAttachments, .findInMessage, .findNextMatch, .findPreviousMatch:
            return false
        }
    }

    /// Whether a command's menu item is enabled: it can run, does not reach
    /// past a compose window or a question in front (`menuAccepts`), and has
    /// one account to pick a mailbox or label of.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when choosing it does something.
    public func menuEnables(_ command: MailCommand) -> Bool {
        menuAccepts(command) && !needsOneAccount(command) && canPerform(command)
    }

    /// Run a command chosen in a menu or by its key equivalent. The check is
    /// made here too, since the menu bar may still show the state from
    /// before the compose window or the question came to the front.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - isARepeat: Whether a held key equivalent asks again; only moving
    ///     about goes on then (`MailCommand.repeatsWhileHeld`).
    /// - Returns: The command's task, or `nil` when it was not run.
    @discardableResult
    func startFromMenu(_ command: MailCommand, isARepeat: Bool = false) -> Task<Void, Never>? {
        guard menuAccepts(command), !isARepeat || command.repeatsWhileHeld else {
            return nil
        }
        return start(command)
    }

    /// Whether a command opens a picker of one account's mailboxes or labels
    /// while conversations of several accounts are selected; it does nothing then.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when the selection is in its way.
    private func needsOneAccount(_ command: MailCommand) -> Bool {
        guard command == .move || command == .label, let rows = bulkTargets else {
            return false
        }
        return accounts(of: rows).count > 1
    }

    /// Whether a compose window has the keyboard and the command is about something behind it.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when it must not run.
    func isBehindComposeWindow(_ command: MailCommand) -> Bool {
        compose.hasKeyboard && !Self.runsInComposeWindow(command)
    }
}
