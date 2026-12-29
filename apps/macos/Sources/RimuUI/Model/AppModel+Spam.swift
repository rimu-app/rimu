import Foundation
import RimuCore

/// "Move to Spam" and "Not Spam": one command (`MailCommand.spam`) whose
/// wording and direction follow where the conversation is (`SpamAction`).
extension AppModel {
    /// What the Spam command would do now: for the selection when there is
    /// one, else for the open or highlighted conversation.
    public var spamState: (action: SpamAction, enabled: Bool) {
        let rows: [MessageRow] = bulkTargets ?? actionRow.map { [$0] } ?? []
        return SpamAction.resolve(rows: rows, in: sidebar.sections)
    }

    /// The Spam command's wording now: "Move to Spam", or "Not Spam" in a Spam folder.
    public var spamTitle: String {
        spamState.action.title
    }

    /// The title of a command as it reads now: the Spam and the delete
    /// command follow the folder, Snooze the conversation, every other command has one title.
    ///
    /// - Parameter command: The command.
    /// - Returns: The title for menus, the palette and tooltips.
    public func currentTitle(of command: MailCommand) -> String {
        switch command {
        case .spam:
            return spamTitle
        case .trash:
            return trashTitle
        case .snooze:
            return snoozeTitle
        case .next, .previous, .archive, .toggleStar, .markUnread, .markRead, .focusSearch, .clearSearch, .undo,
            .sync, .compose, .reply, .replyAll, .forward, .nextInThread, .previousInThread, .lastInThread, .firstInThread,
            .openCommandPalette, .addAccount, .openInNewTab, .closeTab, .openConversation, .goToInbox, .showActivity,
            .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print,
            .printConversation, .copyMessageMarkdown, .copyConversationMarkdown, .toggleRead, .openInNewWindow, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .saveMessage, .saveAllAttachments, .showHeaders,
            .showRawMessage, .findInMessage, .findNextMatch, .findPreviousMatch:
            return command.title
        }
    }

    /// Why the Spam command cannot run now.
    ///
    /// - Returns: The reason, or `nil` when it can run.
    var spamUnavailableReason: String? {
        guard let row = actionRow else {
            return "Open a message first"
        }
        if bulkTargets == nil, row.mailboxId == nil {
            return Self.noMailboxForActions
        }
        return spamState.enabled ? nil : SpamAction.noSpamFolder
    }

    /// Carry out the Spam command on one conversation: the whole
    /// conversation in mailbox lists, the one message in search results,
    /// with "Moved to Spam" or "Moved to Inbox" to undo.
    ///
    /// - Parameter target: What the command acts on.
    func performSpam(on target: CommandTarget) async {
        let state: (action: SpamAction, enabled: Bool) = SpamAction.resolve(rows: target.rows, in: sidebar.sections)
        guard state.enabled else {
            if let row = target.row {
                let reason: String = row.mailboxId == nil ? Self.noMailboxForActions : SpamAction.noSpamFolder
                notice = "\(state.action.title) failed: \(reason)"
            }
            return
        }
        switch state.action {
        case .moveToSpam:
            await move(
                .spam, of: target, label: state.action.doneLabel, failure: state.action.title,
                message: { service, mailbox, message in try service.spam(mailboxId: mailbox, messageId: message) },
                thread: { service, mailbox, thread in try service.spamThread(mailboxId: mailbox, threadId: thread) }
            )
        case .notSpam:
            await move(
                .notSpam, of: target, label: state.action.doneLabel, failure: state.action.title,
                message: { service, mailbox, message in try service.notSpam(mailboxId: mailbox, messageId: message) },
                thread: { service, mailbox, thread in try service.notSpamThread(mailboxId: mailbox, threadId: thread) }
            )
        }
    }

    /// Carry out the Spam command over several conversations: all to Spam,
    /// or, when all are in Spam, all back to their Inboxes. A selection
    /// that mixes the two, or includes an account without a Spam folder,
    /// is left alone.
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - place: Where the command was given.
    func performBulkSpam(on rows: [MessageRow], in place: CommandPlace) async {
        let state: (action: SpamAction, enabled: Bool) = SpamAction.resolve(rows: rows, in: sidebar.sections)
        guard state.enabled else {
            notice = "\(state.action.title) failed: \(SpamAction.noSpamFolder)"
            return
        }
        switch state.action {
        case .moveToSpam:
            await runBulk(.spam, on: rows, in: place)
        case .notSpam:
            await runBulk(.notSpam, on: rows, in: place)
        }
    }
}
