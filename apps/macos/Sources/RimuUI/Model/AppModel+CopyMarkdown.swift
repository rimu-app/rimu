import Foundation
import RimuCore

/// "Copy Message as Markdown" and "Copy Conversation as Markdown": the core
/// makes the text off the main thread, then it goes on the clipboard.
extension AppModel {
    /// How much of what is open is copied.
    enum MarkdownCopyScope: Equatable, Sendable {
        /// One message.
        case message
        /// Every message of the conversation.
        case conversation
    }

    /// Copy what was open when the command was given and say so. Nothing is
    /// put on the clipboard when it fails, also because the message or its
    /// conversation could not be read, or when something else was copied
    /// meanwhile, here or in another app.
    ///
    /// - Parameters:
    ///   - scope: One message or the conversation; a conversation of one
    ///     message is copied as that message.
    ///   - open: What was open; `nil` copies nothing.
    ///   - given: The request it carries out; `nil` for the current task's, or one made now.
    func copyMarkdown(
        _ scope: MarkdownCopyScope, of open: OpenTarget?, for given: MarkdownCopyRequest? = nil
    ) async {
        guard let open else {
            return
        }
        let request: MarkdownCopyRequest = given ?? MarkdownCopyRequest.given ?? requestMarkdownCopy()
        guard markdownCopies.begin(request) else {
            return
        }
        guard Self.isKnown(scope, in: open) else {
            showFailure(MarkdownCopyText.failed)
            return
        }
        let service: MailService = self.service
        let asked: MarkdownScope = Self.markdownScope(scope, of: open)
        let messages: [MarkdownMessage] = Self.markdownMessages(of: open, for: asked)
        let copied: CopiedMarkdown?
        do {
            copied = try await Background.run { try service.copiedMarkdown(messages: messages, scope: asked) }
        } catch {
            copied = nil
        }
        guard markdownCopies.isLast(request) else {
            return
        }
        guard let copied else {
            showFailure(MarkdownCopyText.failed)
            return
        }
        guard !markdownCopies.isOutdated(request, clipboard: environment.clipboardChanges()) else {
            // What was copied since is newer.
            return
        }
        let isWritten: Bool = environment.copyText(copied.markdown)
        markdownCopies.noteWritten(clipboard: environment.clipboardChanges())
        guard isWritten else {
            showFailure(MarkdownCopyText.failed)
            return
        }
        undo.announce(UndoOffer(kind: .copied, label: MarkdownCopyText.done(copied, scope: asked)))
    }

    /// Make a request to copy as Markdown, when its key is pressed or its line is chosen.
    ///
    /// - Returns: The request.
    func requestMarkdownCopy() -> MarkdownCopyRequest {
        markdownCopies.request(clipboard: environment.clipboardChanges())
    }

    /// Whether what is to be copied was read.
    ///
    /// - Parameters:
    ///   - scope: What the command says.
    ///   - open: What was open.
    /// - Returns: `false` when `open` has another message or only a part instead.
    private static func isKnown(_ scope: MarkdownCopyScope, in open: OpenTarget) -> Bool {
        switch scope {
        case .message:
            return open.hasMessage
        case .conversation:
            return open.hasConversation
        }
    }

    /// The messages the core is told about, with how each is shown: what is
    /// folded on screen is not copied.
    ///
    /// - Parameters:
    ///   - open: What was open.
    ///   - scope: What the core is asked to copy.
    /// - Returns: The messages, oldest first.
    private static func markdownMessages(of open: OpenTarget, for scope: MarkdownScope) -> [MarkdownMessage] {
        let copied: [MessageRow]
        switch scope {
        case .conversation:
            copied = open.messages
        case .message:
            copied = [open.message]
        }
        return copied.compactMap { message in
            open.views[message.id].map { view in
                MarkdownMessage(
                    messageId: message.id, date: MarkdownCopyText.date(message.date),
                    translation: open.translations[message.id], layout: view.layout, allowRemote: view.allowRemote,
                    terms: view.terms, quotes: view.quotes)
            }
        }
    }

    /// What the core is asked to copy.
    ///
    /// - Parameters:
    ///   - scope: What the command says.
    ///   - open: What was open.
    /// - Returns: The scope; the message when the conversation has no other.
    private static func markdownScope(_ scope: MarkdownCopyScope, of open: OpenTarget) -> MarkdownScope {
        switch scope {
        case .conversation where open.messages.count > 1:
            return .conversation(subject: open.subject)
        case .message, .conversation:
            return .message(messageId: open.message.id)
        }
    }
}
