import Foundation

/// The one gate in front of everything that acts on the mail in a window:
/// keys, the menu bar and its submenus, the palette, buttons, row menus,
/// accessibility actions and links. While a question is prepared for a
/// window or is on its screen, or an editor is about to come in front, that
/// mail is out of reach by every way: what is offered is off, and what is
/// asked for all the same does nothing. A new way to act on mail asks here
/// (`CommandGateTests` lists them).
///
/// What stays: writing something new, looking for mail, windows that show no
/// mail, the answer to the question itself, and choosing another row, tab or mailbox.
extension AppModel {
    /// Whether a command leaves the mail in the window alone, and so works
    /// also while that is out of reach.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for one that needs no mail and opens nothing over the window.
    static func needsNoMail(_ command: MailCommand) -> Bool {
        switch command {
        case .compose, .sync, .addAccount, .showActivity:
            return true
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead,
            .focusSearch, .clearSearch, .undo, .reply, .replyAll, .forward, .nextInThread, .previousInThread,
            .lastInThread, .firstInThread, .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox,
            .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print,
            .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch, .saveMessage, .saveAllAttachments, .showHeaders, .showRawMessage,
            .filterUnread, .filterStarred, .filterAttachments, .findInMessage, .findNextMatch, .findPreviousMatch,
            .openCommandPalette:
            return false
        }
    }

    /// Whether the mail in a window is out of reach: a question is on its
    /// screen or prepared for it, or an editor is about to have the keyboard.
    ///
    /// - Parameter window: The window.
    /// - Returns: `true` when nothing may act on it.
    func isOutOfReach(in window: MailWindow) -> Bool {
        question(in: window) != nil || isAboutToBeCovered(window)
    }

    /// Whether something clicked in a window may begin. A click is a choice
    /// of its own: the keys no longer belong to an editor that is still to
    /// come. In front of a question, or one that is prepared, it does nothing.
    ///
    /// - Parameter window: The window.
    /// - Returns: `false` when nothing may act on that window's mail.
    func acceptsClick(in window: MailWindow) -> Bool {
        guard question(in: window) == nil, !questions.areExpected(in: window) else {
            return false
        }
        editors.giveUp()
        return true
    }

    /// Whether something clicked in the window with the keyboard may begin (`acceptsClick(in:)`).
    ///
    /// - Returns: `false` when nothing may act on the mail in it.
    func acceptsClickInFront() -> Bool {
        acceptsClick(in: windowInFront)
    }

    /// Whether something clicked in a conversation may begin (`acceptsClick(in:)`).
    ///
    /// - Parameter shown: The conversation's reader.
    /// - Returns: `false` when nothing may act on the mail in its window.
    func acceptsClick(in shown: ReaderModel) -> Bool {
        acceptsClick(in: window(of: shown))
    }

    /// Whether a command may begin now, by whatever way it is given.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` when it is about mail that is out of reach, or
    ///   would open the palette in front of a question.
    func accepts(_ command: MailCommand) -> Bool {
        if Self.needsNoMail(command) {
            return true
        }
        if sources.focused != nil, Self.actsOnSourceWindow(command) {
            // A message's source has its own window; nothing is over that.
            return true
        }
        if command == .openCommandPalette, isOutOfReach(in: mainWindow) {
            // It opens in the main window.
            return false
        }
        return !isOutOfReach(in: windowInFront)
    }

    /// Whether the menu bar, its submenus and key equivalents may give a
    /// command: not about mail behind a compose window, nor behind a menu,
    /// picker or popover of the main window or a message's "More" menu. Those
    /// take the keys (`suspendsWindowShortcuts`), and a key equivalent is a key too.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` when it must not run.
    func menuAccepts(_ command: MailCommand) -> Bool {
        guard accepts(command), !isBehindComposeWindow(command), !isForMailBehindSource(command) else {
            return false
        }
        if Self.needsNoMail(command) || command == .openCommandPalette || sources.focused != nil {
            return true
        }
        if let window = messageWindows.focused {
            return !hasMessageMenu(in: .message(window.id))
        }
        return !WindowOverlay.allCases.contains { $0.isOpen(in: self) }
    }
}
