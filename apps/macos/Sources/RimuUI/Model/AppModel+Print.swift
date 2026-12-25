import Foundation
import RimuCore

/// Printing (Figma "20 · Print"): which message or conversation a print
/// covers, gathering what goes on the page, and handing it to the printer.
extension AppModel {
    /// Why Print cannot run now: nothing is open, or several conversations
    /// are selected (a selection is not printed).
    var printUnavailableReason: String? {
        if bulkTargets != nil {
            return "Not for several conversations"
        }
        return actionRow == nil ? "Open a message first" : nil
    }

    /// `⌘P` or `⌥⌘P`: print the open conversation's message a reply would
    /// answer, or all of its messages, oldest first. Remote images print
    /// only for messages they are loaded for on screen.
    ///
    /// - Parameter scope: One message or the whole conversation.
    public func printOpen(_ scope: PrintScope) async {
        await printOpen(scope, of: openTarget)
    }

    /// Print what was open when the command was given.
    ///
    /// - Parameters:
    ///   - scope: One message or the whole conversation.
    ///   - open: What was open; `nil` prints nothing.
    func printOpen(_ scope: PrintScope, of open: OpenTarget?) async {
        guard let open else {
            return
        }
        switch scope {
        case .message:
            await printMessages([open.message], subjectOf: open.row, scope: .message, remoteAllowed: open.remoteAllowed)
        case .conversation:
            await printMessages(
                open.messages.isEmpty ? [open.row] : open.messages, subjectOf: open.row, scope: .conversation,
                remoteAllowed: open.remoteAllowed)
        }
    }

    /// The right-click menu's Print…: on the open row what `⌘P` does; on any
    /// other row that row's message (a child row's own message), without
    /// opening it and with remote images as the sender's rule has them.
    ///
    /// - Parameter target: The menu's target.
    func printRow(of target: RowMenuTarget) async {
        switch target {
        case .conversation(let id):
            if bulkTargets == nil, list.selection == .conversation(id), reader.state.row?.id == id {
                await printOpen(.message)
                return
            }
            guard let row = list.rows.first(where: { $0.id == id }) else {
                return
            }
            await printMessages([row], subjectOf: row, scope: .message, remoteAllowed: [])
        case .child(let rowID, let messageID):
            guard let row = list.rows.first(where: { $0.id == rowID }),
                let message = list.children(of: rowID).first(where: { $0.id == messageID })
            else {
                return
            }
            await printMessages([message], subjectOf: row, scope: .message, remoteAllowed: [])
        case .selection, .outgoing, .savedSearch, .folder, .smartMailbox:
            return
        }
    }

    /// Render messages for paper and print them. A failure shows
    /// "Could not print: …" and prints nothing.
    ///
    /// - Parameters:
    ///   - rows: The messages, oldest first.
    ///   - subjectRow: The row whose subject heads the page.
    ///   - scope: One message or the whole conversation.
    ///   - remoteAllowed: Messages whose remote images were loaded once on screen.
    func printMessages(_ rows: [MessageRow], subjectOf subjectRow: MessageRow, scope: PrintScope, remoteAllowed: Set<UInt64>)
        async
    {
        let service: MailService = self.service
        let simplifiedIDs: Set<UInt64> = Set(rows.map(\.id).filter { simplified.isSimplified($0) })
        let printed: [PrintedMessage]
        do {
            printed = try await Background.run {
                try rows.map { row in
                    // Rendered afresh: no search highlights on paper, and every quoted message shown;
                    // in the layout the message has on screen.
                    var body: RenderedBody = try service.renderMessageLaidOut(
                        messageId: row.id, allowRemote: remoteAllowed.contains(row.id), terms: [],
                        layout: simplifiedIDs.contains(row.id) ? .simplified : .asSent)
                    body.document = QuoteFolding.showing(.all, in: body.document)
                    let details: MessageDetailsInfo? = try? service.messageDetails(messageId: row.id)
                    return AppModel.printedMessage(row: row, body: body, details: details)
                }
            }
        } catch {
            notice = "Could not print: \(ErrorText.describe(error))"
            return
        }
        guard
            let job = PrintDocument.job(
                subject: MessageFormatting.subject(of: subjectRow), messages: printed, scope: scope)
        else {
            notice = "Could not print: the message could not be laid out"
            return
        }
        let loader: CIDSchemeHandler.Loader = reader.inlineImageLoader
        if !(await environment.printer.print(job, loader: loader)) {
            notice = "Could not print: the page could not be prepared"
        }
    }

    /// A message as it goes on paper.
    ///
    /// - Parameters:
    ///   - row: The message's row.
    ///   - body: Its rendered body.
    ///   - details: Its header details; without them the row's sender is all there is.
    /// - Returns: The printed message.
    nonisolated static func printedMessage(row: MessageRow, body: RenderedBody, details: MessageDetailsInfo?)
        -> PrintedMessage
    {
        var from: [Person] = details?.from ?? []
        if from.isEmpty, let email = row.fromEmail {
            from = [Person(name: row.fromName, email: email)]
        }
        let remoteLoaded: Bool
        switch body.remote {
        case .blocked:
            // A mail that surely loads nothing is as good as loaded: it holds no other message back.
            remoteLoaded = body.isSelfContained
        case .loadedOnce, .alwaysForSender:
            remoteLoaded = true
        }
        return PrintedMessage(
            id: row.id, from: from, to: details?.to ?? [], cc: details?.cc ?? [], date: row.date,
            attachments: details?.attachments ?? [], document: body.document, remoteLoaded: remoteLoaded)
    }
}
