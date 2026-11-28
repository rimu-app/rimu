import ShideCore

/// Everything the UI asks of the mail core.
///
/// The real implementation (`ShideMailService`) forwards to the Rust bridge;
/// tests use a fake. Every method may block (disk, index, network), so callers
/// must run them off the main thread, normally through `Background.run`.
/// The records (`MessageRow`, `MailboxInfo` and so on) are the bridge's own
/// plain value types.
public protocol MailService: AnyObject, Sendable {
    /// All accounts, in creation order.
    ///
    /// - Returns: The accounts.
    /// - Throws: `ShideError` when the store fails.
    func accounts() throws -> [AccountInfo]

    /// The mailboxes of one account with their counts, in the core's order.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The mailboxes; the UI orders them with `MailboxOrdering`.
    /// - Throws: `ShideError` when the store fails.
    func mailboxes(accountId: Int64) throws -> [MailboxInfo]

    /// One window of a mailbox, newest first.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window; fewer than `limit` at the end.
    /// - Throws: `ShideError` when the store fails.
    func messages(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// One window of search results, best first.
    ///
    /// - Parameters:
    ///   - query: Text in Shide's query language.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The total hit count and the rows of the window.
    /// - Throws: `ShideError.Invalid` for a malformed query, others on failure.
    func search(query: String, offset: UInt32, limit: UInt32) throws -> SearchResults

    /// Render a message body as a sanitized HTML document.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote images may load for this message.
    /// - Returns: The document and whether remote content was blocked.
    /// - Throws: `ShideError.NotFound` when the message is gone.
    func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody

    /// Fetch an inline image referenced by a `shide-cid:` URL.
    ///
    /// - Parameters:
    ///   - messageId: The message the image belongs to.
    ///   - contentId: The decoded content id.
    /// - Returns: The image, or `nil` when the message has no such part.
    /// - Throws: `ShideError` when the message cannot be read.
    func inlineImage(messageId: UInt64, contentId: String) throws -> InlineImage?

    /// Mark a message read or unread.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    ///   - read: The wanted state.
    /// - Returns: The undoable action id, or `nil` when nothing changed.
    /// - Throws: `ShideError` on failure.
    func setRead(mailboxId: Int64, messageId: UInt64, read: Bool) throws -> Int64?

    /// Star or unstar a message.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    ///   - starred: The wanted state.
    /// - Returns: The undoable action id, or `nil` when nothing changed.
    /// - Throws: `ShideError` on failure.
    func setStarred(mailboxId: Int64, messageId: UInt64, starred: Bool) throws -> Int64?

    /// Archive a message.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    /// - Returns: The undoable action id.
    /// - Throws: `ShideError` on failure, for example when there is no archive.
    func archive(mailboxId: Int64, messageId: UInt64) throws -> Int64

    /// Move a message to Trash.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    /// - Returns: The undoable action id.
    /// - Throws: `ShideError` on failure.
    func trash(mailboxId: Int64, messageId: UInt64) throws -> Int64

    /// Undo an action that has not reached the server yet.
    ///
    /// - Parameter actionId: An id returned by one of the action methods.
    /// - Returns: `true` when undone, `false` when it was already sent.
    /// - Throws: `ShideError` on failure.
    func undo(actionId: Int64) throws -> Bool

    /// Run one blocking sync round for an account.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - password: The account password; never stored by the core.
    /// - Returns: What the round did.
    /// - Throws: `ShideError.Login`, `ShideError.Network` and others.
    func sync(accountId: Int64, password: String) throws -> SyncSummary

    /// Header details of a message: people, attachments, the mailbox to act on.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The details.
    /// - Throws: `ShideError.NotFound` when the message is gone.
    func messageDetails(messageId: UInt64) throws -> MessageDetailsInfo

    /// Prepare a reply draft: recipients, `Re:` subject and the quoted original.
    ///
    /// - Parameters:
    ///   - messageId: The message replied to.
    ///   - replyAll: Whether to include the other recipients.
    /// - Returns: The draft, its body starting with two blank lines above the quote.
    /// - Throws: `ShideError.NotFound` when the message is gone.
    func replyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo

    /// Render Markdown as a complete, CSP-wrapped HTML document for the live preview.
    ///
    /// - Parameter markdown: The draft body.
    /// - Returns: The document.
    func previewMarkdown(markdown: String) -> String

    /// Queue a message for sending; the next sync after the undo window sends it.
    ///
    /// - Parameter draft: The message.
    /// - Returns: The outbox id for `cancelSend(outboxId:)`.
    /// - Throws: `ShideError.Invalid` for a draft the core refuses, others on failure.
    func send(draft: DraftInfo) throws -> Int64

    /// Take a message back out of the outbox.
    ///
    /// - Parameter outboxId: The id `send(draft:)` returned.
    /// - Returns: `true` when cancelled, `false` when it was already sent.
    /// - Throws: `ShideError` on failure.
    func cancelSend(outboxId: Int64) throws -> Bool

    /// The outbox of an account, oldest first.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The entries.
    /// - Throws: `ShideError` when the store fails.
    func outbox(accountId: Int64) throws -> [OutboxEntry]

    /// The unified smart mailboxes (All inboxes, Starred, Drafts, Sent, Archive,
    /// Spam, Trash) with counts across accounts, in sidebar order.
    ///
    /// - Returns: The smart mailboxes.
    /// - Throws: `ShideError` when the store fails.
    func smartMailboxes() throws -> [SmartMailboxInfo]

    /// One window of a smart mailbox, newest first; each row names its mailbox.
    ///
    /// - Parameters:
    ///   - kind: The smart mailbox.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window.
    /// - Throws: `ShideError` when the store fails.
    func smartMessages(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// Fetch one attachment of a message, to preview, open or save it.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - index: The attachment's position in `MessageDetailsInfo.attachments`.
    /// - Returns: The file, or `nil` when there is none at that position.
    /// - Throws: `ShideError` when the message cannot be read.
    func attachment(messageId: UInt64, index: UInt32) throws -> AttachmentFile?

    /// Suggest recipients for text typed in an address field, people written
    /// to often and recently first.
    ///
    /// - Parameters:
    ///   - typed: The text typed so far.
    ///   - limit: The maximum number of suggestions.
    /// - Returns: The suggestions.
    /// - Throws: `ShideError` when the store fails.
    func suggestRecipients(typed: String, limit: UInt32) throws -> [Person]
}
