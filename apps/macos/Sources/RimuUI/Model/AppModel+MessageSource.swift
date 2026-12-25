import Foundation
import RimuCore

/// Save Message…, Show Headers and Show Raw Message (Figma "37 · Save
/// message and show original"): which message they take, writing it to a
/// file as it was delivered, and opening its source window.
extension AppModel {
    /// Why the three commands cannot run now: Print's reasons (nothing is
    /// open, or several conversations are selected). A source window with
    /// the keyboard always has its own message to act on.
    var sourceUnavailableReason: String? {
        sources.focused == nil ? printUnavailableReason : nil
    }

    /// The message the commands take in the open conversation: the one a
    /// reply would answer, as Print… does; `nil` when they cannot run.
    var openSourceMessage: MessageRow? {
        guard printUnavailableReason == nil, let row = actionRow else {
            return nil
        }
        let shown: ReaderModel = activeReader
        let messages: [MessageRow] = shown.state.row?.id == row.id ? shown.state.messages.map(\.message) : []
        return messages.first { $0.id == shown.replyTargetID } ?? row
    }

    /// The message a right-click menu's item takes: on the open row the one
    /// the keys take; on any other row that row's message; on a child row
    /// its own message.
    ///
    /// - Parameter target: The menu's target.
    /// - Returns: The message, or `nil` when the row is gone or the target is not a message.
    func sourceMessage(of target: RowMenuTarget) -> MessageRow? {
        switch target {
        case .conversation(let id):
            if bulkTargets == nil, list.selection == .conversation(id), reader.state.row?.id == id {
                return openSourceMessage
            }
            return list.rows.first { $0.id == id }
        case .child(let rowID, let messageID):
            return list.children(of: rowID).first { $0.id == messageID }
        case .selection, .outgoing, .savedSearch, .folder, .smartMailbox:
            return nil
        }
    }

    /// `⇧⌘S`: save the message a reply would answer as an .eml file, after
    /// asking where. In a source window, that window's message.
    public func saveMessageOpen() async {
        if let window = sources.focused {
            await saveMessage(id: window.messageID, subject: window.subject)
            return
        }
        guard let message = openSourceMessage else {
            return
        }
        await saveMessage(id: message.id, subject: message.subject)
    }

    /// `⇧⌘H` or `⌥⌘U`: show the headers or the raw text of the message a
    /// reply would answer, in its source window. In a source window, switch
    /// that window's view.
    ///
    /// - Parameter view: The view to show.
    public func showSourceOpen(_ view: MessageSourceView) async {
        if let window = sources.focused {
            window.view = view
            return
        }
        guard let message = openSourceMessage else {
            return
        }
        await showSource(of: message, view: view)
    }

    /// The right-click menu's Save Message….
    ///
    /// - Parameter target: The menu's target.
    func saveMessageRow(of target: RowMenuTarget) async {
        guard let message = sourceMessage(of: target) else {
            return
        }
        await saveMessage(id: message.id, subject: message.subject)
    }

    /// The right-click menu's Show Headers or Show Raw Message.
    ///
    /// - Parameters:
    ///   - target: The menu's target.
    ///   - view: The view to show.
    func showSourceRow(of target: RowMenuTarget, view: MessageSourceView) async {
        guard let message = sourceMessage(of: target) else {
            return
        }
        await showSource(of: message, view: view)
    }

    /// Open a message's source window on a view (or bring its open window
    /// forward on that view) and read the message into it.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - view: The view to show.
    public func showSource(of message: MessageRow, view: MessageSourceView) async {
        let opened: (window: MessageSourceModel, isNew: Bool) = sources.open(
            messageID: message.id, title: MessageFormatting.subject(of: message), subject: message.subject, view: view,
            service: service)
        if opened.isNew {
            await opened.window.load()
        }
    }

    /// Ask where to save a message, then save it there. Cancelling the
    /// panel saves nothing.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - subject: Its subject as written; the offered file name comes from it.
    public func saveMessage(id: UInt64, subject: String) async {
        let name: String = MessageSourceText.fileName(subject: subject)
        guard let destination = await environment.savePanel.destination(suggestedName: name) else {
            return
        }
        await saveMessage(id: id, to: destination)
    }

    /// Write a message to a file exactly as it was delivered, marked as
    /// downloaded like a saved attachment: written and marked beside the
    /// destination, then moved over it, so a failure leaves what was there.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - destination: The file to write.
    /// - Returns: Whether the file was written (a notice says why not).
    @discardableResult
    public func saveMessage(id: UInt64, to destination: URL) async -> Bool {
        let service: MailService = self.service
        let session: AttachmentSession = attachmentSession
        do {
            _ = try await Background.run {
                let data: Data = try service.rawMessage(messageId: id)
                return try session.saveMarked(data, in: destination.deletingLastPathComponent()) { file in
                    try AttachmentSession.install(file, replacing: destination)
                }
            }
            return true
        } catch {
            notice = "Could not save the message: \(ErrorText.describe(error))"
            return false
        }
    }
}
