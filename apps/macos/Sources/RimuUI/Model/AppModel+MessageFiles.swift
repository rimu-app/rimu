import Foundation
import RimuCore

/// Messages opened from an .eml file (Figma "37 · Save message and show
/// original", "Message window, opened from a file"): the file is read into
/// a message window and nothing is added to the store or to any account.
/// Also what the source window with the keyboard means for the three
/// source commands.
extension AppModel {
    /// Shown when a file is not a readable message.
    public static let notAMessageFile: String = "Could not open the file: it is not an email message."
    /// Files larger than this are not read (no message is this large).
    public static let messageFileLimit: Int = 200 * 1024 * 1024

    /// Whether a row is a message opened from a file.
    ///
    /// - Parameter row: The row.
    /// - Returns: `true` for a file's message.
    public func isMessageFile(_ row: MessageRow) -> Bool {
        messageFileNames[row.id] != nil
    }

    /// The line under the subject of a message opened from a file.
    ///
    /// - Parameter fileName: The file's name.
    /// - Returns: "Opened from the file “name” · Not in a mailbox".
    public static func messageFileCaption(fileName: String) -> String {
        "Opened from the file “\(fileName)” · Not in a mailbox"
    }

    /// Open an .eml file in a message window (Open With, a drop on the
    /// Dock icon). The message is parsed from the file only. A file that is
    /// already open comes to the front. A file that is not a readable
    /// message opens nothing and shows `notAMessageFile`.
    ///
    /// - Parameter url: The file.
    public func openMessageFile(_ url: URL) async {
        environment.activateApp()
        let path: String = url.standardizedFileURL.path
        if let id = messageFileIDs[path], let open = messageWindows.windows.first(where: { $0.rowID == id }) {
            messageWindows.requestWindow(open.id)
            return
        }
        let service: MailService = self.service
        let limit: Int = Self.messageFileLimit
        let row: MessageRow
        do {
            row = try await Background.run {
                let size: Int = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= limit else {
                    throw RimuError.Invalid(message: "the file is too large")
                }
                return try service.openMessageFile(bytes: try Data(contentsOf: url))
            }
        } catch {
            notice = Self.notAMessageFile
            return
        }
        notice = nil
        messageFileNames[row.id] = url.lastPathComponent
        messageFileIDs[path] = row.id
        let window: MailTab = MailTab(
            row: row, service: service, shownQuotes: { [general] in general.shownQuotes },
            translationTarget: { [translation] in translation.target },
            alwaysTranslated: { [translation] in translation.settings.alwaysLanguages },
            simplifies: { [simplified] in simplified.isSimplified($0) })
        messageWindows.open(window)
        await window.load(row, expanding: nil)
    }

    /// Whether a command works on a message opened from a file: everything
    /// but the commands that change the message's copy in a mailbox, which
    /// it does not have.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` for archive, trash, spam, snooze, star, read state, move and label.
    static func runsOnMessageFile(_ command: MailCommand) -> Bool {
        switch command {
        case .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead, .move, .label:
            return false
        case .next, .previous, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward,
            .nextInThread, .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount,
            .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox, .showActivity, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments,
            .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments,
            .findInMessage, .findNextMatch, .findPreviousMatch:
            return true
        }
    }

    /// Why a command cannot run on the message the commands act on now,
    /// when that is a message opened from a file.
    ///
    /// - Parameter command: The command.
    /// - Returns: `noMailboxForActions` for a command that needs a mailbox
    ///   copy, else `nil` (also when the message is a stored one).
    func messageFileUnavailableReason(_ command: MailCommand) -> String? {
        guard !Self.runsOnMessageFile(command), let row = detached?.reader.state.row, isMessageFile(row) else {
            return nil
        }
        return Self.noMailboxForActions
    }

    /// Whether a command is about the source window that has the keyboard.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for Save Message…, Show Headers and Show Raw Message.
    static func actsOnSourceWindow(_ command: MailCommand) -> Bool {
        switch command {
        case .saveMessage, .showHeaders, .showRawMessage:
            return true
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead,
            .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward, .nextInThread,
            .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount, .openInNewTab,
            .openInNewWindow, .closeTab, .openConversation, .goToInbox, .showActivity, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .saveAllAttachments,
            .findInMessage, .findNextMatch, .findPreviousMatch:
            return false
        }
    }

    /// Whether a command would copy the mail behind the source window that
    /// has the keyboard: that is not what the user looks at.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for the two that copy as Markdown, with a source window in front.
    func isForMailBehindSource(_ command: MailCommand) -> Bool {
        sources.focused != nil && (command == .copyMessageMarkdown || command == .copyConversationMarkdown)
    }

    /// Carry out a source command for the source window that has the
    /// keyboard: save its message, or switch its view.
    ///
    /// - Parameters:
    ///   - command: One of the three source commands; any other does nothing.
    ///   - target: What had the keyboard when the command was given.
    func performInSourceWindow(_ command: MailCommand, of target: CommandTarget) async {
        switch command {
        case .saveMessage:
            await saveMessageOpen(of: target)
        case .showHeaders:
            await showSourceOpen(.headers, of: target)
        case .showRawMessage:
            await showSourceOpen(.raw, of: target)
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead,
            .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward, .nextInThread,
            .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount, .openInNewTab,
            .openInNewWindow, .closeTab, .openConversation, .goToInbox, .showActivity, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .saveAllAttachments,
            .findInMessage, .findNextMatch, .findPreviousMatch:
            return
        }
    }
}
