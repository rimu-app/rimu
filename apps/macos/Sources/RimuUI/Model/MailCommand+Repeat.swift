extension MailCommand {
    /// Whether holding the command's key runs it again and again.
    ///
    /// Moving through the list, the conversation and the matches does. Everything else
    /// acts once per press: a key held a moment too long must not archive,
    /// trash, mark or undo its way through the mail that comes next.
    var repeatsWhileHeld: Bool {
        switch self {
        case .next, .previous, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .extendSelectionDown,
            .extendSelectionUp, .findNextMatch, .findPreviousMatch:
            return true
        case .archive, .trash, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .markRead, .toggleRead, .undo,
            .reply, .replyAll, .forward, .compose, .toggleSelection, .selectAll, .focusSearch, .clearSearch, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .sync, .openInNewTab, .openInNewWindow, .closeTab,
            .openConversation, .goToInbox, .openCommandPalette, .addAccount, .showActivity, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .saveMessage, .saveAllAttachments, .showHeaders, .showRawMessage, .findInMessage:
            return false
        }
    }
}
