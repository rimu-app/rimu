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
            .printConversation, .saveSearch, .saveMessage, .saveAllAttachments, .showHeaders, .showRawMessage,
            .filterUnread, .filterStarred, .filterAttachments, .findInMessage, .findNextMatch, .findPreviousMatch,
            .openCommandPalette:
            return false
        }
    }

    /// Whether the mail in a window is out of reach: a question is on its
    /// screen or prepared for it, or an editor is about to have the keyboard.
    ///
    /// - Parameter window: The message window; `nil` for the main window.
    /// - Returns: `true` when nothing may act on it.
    func isOutOfReach(inMessageWindow window: UUID?) -> Bool {
        question(inMessageWindow: window) != nil || isAboutToBeCovered(window)
    }

    /// Whether something clicked in a window may begin. A click is a choice
    /// of its own: the keys no longer belong to an editor that is still to
    /// come. In front of a question, or one that is prepared, it does nothing.
    ///
    /// - Parameter window: The message window; `nil` for the main window.
    /// - Returns: `false` when nothing may act on that window's mail.
    func acceptsClick(inMessageWindow window: UUID?) -> Bool {
        guard question(inMessageWindow: window) == nil, !questions.areExpected(in: window) else {
            return false
        }
        compose.stopExpectingKeyboard()
        return true
    }

    /// Whether something clicked in the window with the keyboard may begin (`acceptsClick(inMessageWindow:)`).
    ///
    /// - Returns: `false` when nothing may act on the mail in it.
    func acceptsClickInFront() -> Bool {
        acceptsClick(inMessageWindow: messageWindows.focused?.id)
    }

    /// Whether something clicked in a conversation may begin (`acceptsClick(inMessageWindow:)`).
    ///
    /// - Parameter shown: The conversation's reader.
    /// - Returns: `false` when nothing may act on the mail in its window.
    func acceptsClick(in shown: ReaderModel) -> Bool {
        acceptsClick(inMessageWindow: messageWindows.windows.first { $0.reader === shown }?.id)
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
        if command == .openCommandPalette, isOutOfReach(inMessageWindow: nil) {
            // It opens in the main window.
            return false
        }
        return !isOutOfReach(inMessageWindow: messageWindows.focused?.id)
    }

    /// Whether the menu bar, its submenus and key equivalents may give a
    /// command: not about mail behind a compose window, nor behind a menu,
    /// picker or popover of the main window. Those take the keys
    /// (`suspendsWindowShortcuts`), and a key equivalent is a key too.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` when it must not run.
    func menuAccepts(_ command: MailCommand) -> Bool {
        guard accepts(command), !isBehindComposeWindow(command) else {
            return false
        }
        if Self.needsNoMail(command) || command == .openCommandPalette || messageWindows.focused != nil
            || sources.focused != nil
        {
            return true
        }
        return !WindowOverlay.allCases.contains { $0.isOpen(in: self) }
    }
}
