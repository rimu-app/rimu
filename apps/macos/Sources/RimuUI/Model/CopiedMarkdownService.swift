import RimuCore

/// What the UI asks of the mail core to copy mail as Markdown.
public protocol CopiedMarkdownService: AnyObject, Sendable {
    /// One message or a whole conversation as Markdown for the clipboard.
    ///
    /// - Parameters:
    ///   - messages: Every message of the conversation, oldest first, also
    ///     for one message: what it quotes of the others is left out.
    ///   - scope: What is copied.
    /// - Returns: The text, and how many messages are in it.
    /// - Throws: `RimuError.NotFound` when a message is gone, others when it
    ///   cannot be read or translated.
    func copiedMarkdown(messages: [MarkdownMessage], scope: MarkdownScope) throws -> CopiedMarkdown
}

extension RimuMailService {
    /// Forwards to `Rimu.copiedMarkdown(messages:scope:)`.
    ///
    /// - Parameters:
    ///   - messages: Every message of the conversation, oldest first.
    ///   - scope: What is copied.
    /// - Returns: The text, and how many messages are in it.
    public func copiedMarkdown(messages: [MarkdownMessage], scope: MarkdownScope) throws -> CopiedMarkdown {
        try core.copiedMarkdown(messages: messages, scope: scope)
    }
}
