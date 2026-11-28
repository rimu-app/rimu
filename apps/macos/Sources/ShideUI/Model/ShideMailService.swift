import Foundation
import ShideCore

/// `MailService` over the real Rust core.
///
/// A thin forwarder: each method calls the matching blocking bridge method.
/// Callers keep these calls off the main thread.
public final class ShideMailService: MailService {
    /// The bridge object; thread-safe on the Rust side.
    private let core: Shide

    /// Wrap an already opened core.
    ///
    /// - Parameter core: The bridge object.
    public init(core: Shide) {
        self.core = core
    }

    /// Open the core in a data directory. Blocks; call off the main thread.
    ///
    /// - Parameters:
    ///   - dataDirectory: The data directory (created if missing).
    ///   - semantic: Whether to load the embedding model for semantic search.
    /// - Returns: The service.
    /// - Throws: `ShideError.Storage` when the directory is locked or broken.
    public static func open(dataDirectory: URL, semantic: Bool) throws -> ShideMailService {
        ShideMailService(core: try Shide.open(dataDir: dataDirectory.path, semantic: semantic))
    }

    /// Forwards to `Shide.accounts()`.
    ///
    /// - Returns: All accounts.
    public func accounts() throws -> [AccountInfo] {
        try core.accounts()
    }

    /// Forwards to `Shide.mailboxes(accountId:)`.
    ///
    /// - Returns: The account's mailboxes.
    public func mailboxes(accountId: Int64) throws -> [MailboxInfo] {
        try core.mailboxes(accountId: accountId)
    }

    /// Forwards to `Shide.messages(mailboxId:offset:limit:)`.
    ///
    /// - Returns: One window of rows.
    public func messages(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.messages(mailboxId: mailboxId, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.search(query:offset:limit:)`.
    ///
    /// - Returns: One window of hits.
    public func search(query: String, offset: UInt32, limit: UInt32) throws -> SearchResults {
        try core.search(query: query, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.renderMessage(messageId:allowRemote:)`.
    ///
    /// - Returns: The rendered body.
    public func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody {
        try core.renderMessage(messageId: messageId, allowRemote: allowRemote)
    }

    /// Forwards to `Shide.inlineImage(messageId:contentId:)`.
    ///
    /// - Returns: The image or `nil`.
    public func inlineImage(messageId: UInt64, contentId: String) throws -> InlineImage? {
        try core.inlineImage(messageId: messageId, contentId: contentId)
    }

    /// Forwards to `Shide.setRead(mailboxId:messageId:read:)`.
    ///
    /// - Returns: The action id or `nil`.
    public func setRead(mailboxId: Int64, messageId: UInt64, read: Bool) throws -> Int64? {
        try core.setRead(mailboxId: mailboxId, messageId: messageId, read: read)
    }

    /// Forwards to `Shide.setStarred(mailboxId:messageId:starred:)`.
    ///
    /// - Returns: The action id or `nil`.
    public func setStarred(mailboxId: Int64, messageId: UInt64, starred: Bool) throws -> Int64? {
        try core.setStarred(mailboxId: mailboxId, messageId: messageId, starred: starred)
    }

    /// Forwards to `Shide.archive(mailboxId:messageId:)`.
    ///
    /// - Returns: The action id.
    public func archive(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try core.archive(mailboxId: mailboxId, messageId: messageId)
    }

    /// Forwards to `Shide.trash(mailboxId:messageId:)`.
    ///
    /// - Returns: The action id.
    public func trash(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try core.trash(mailboxId: mailboxId, messageId: messageId)
    }

    /// Forwards to `Shide.undo(actionId:)`.
    ///
    /// - Returns: Whether the action was undone.
    public func undo(actionId: Int64) throws -> Bool {
        try core.undo(actionId: actionId)
    }

    /// Forwards to `Shide.sync(accountId:password:)`.
    ///
    /// - Returns: The round's summary.
    public func sync(accountId: Int64, password: String) throws -> SyncSummary {
        try core.sync(accountId: accountId, password: password)
    }

    /// Forwards to `Shide.messageDetails(messageId:)`.
    ///
    /// - Returns: The message's header details.
    public func messageDetails(messageId: UInt64) throws -> MessageDetailsInfo {
        try core.messageDetails(messageId: messageId)
    }

    /// Forwards to `Shide.replyDraft(messageId:replyAll:)`.
    ///
    /// - Returns: The reply draft.
    public func replyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo {
        try core.replyDraft(messageId: messageId, replyAll: replyAll)
    }

    /// Forwards to `Shide.previewMarkdown(markdown:)`.
    ///
    /// - Returns: The preview document.
    public func previewMarkdown(markdown: String) -> String {
        core.previewMarkdown(markdown: markdown)
    }

    /// Forwards to `Shide.send(draft:)`.
    ///
    /// - Returns: The outbox id.
    public func send(draft: DraftInfo) throws -> Int64 {
        try core.send(draft: draft)
    }

    /// Forwards to `Shide.cancelSend(outboxId:)`.
    ///
    /// - Returns: Whether the message was taken back.
    public func cancelSend(outboxId: Int64) throws -> Bool {
        try core.cancelSend(outboxId: outboxId)
    }

    /// Forwards to `Shide.outbox(accountId:)`.
    ///
    /// - Returns: The account's outbox entries.
    public func outbox(accountId: Int64) throws -> [OutboxEntry] {
        try core.outbox(accountId: accountId)
    }

    /// Forwards to `Shide.smartMailboxes()`.
    ///
    /// - Returns: The smart mailboxes with counts.
    public func smartMailboxes() throws -> [SmartMailboxInfo] {
        try core.smartMailboxes()
    }

    /// Forwards to `Shide.smartMessages(kind:offset:limit:)`.
    ///
    /// - Returns: One window of rows.
    public func smartMessages(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.smartMessages(kind: kind, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.attachment(messageId:index:)`.
    ///
    /// - Returns: The attachment file or `nil`.
    public func attachment(messageId: UInt64, index: UInt32) throws -> AttachmentFile? {
        try core.attachment(messageId: messageId, index: index)
    }

    /// Forwards to `Shide.suggestRecipients(typed:limit:)`.
    ///
    /// - Returns: The suggested people.
    public func suggestRecipients(typed: String, limit: UInt32) throws -> [Person] {
        try core.suggestRecipients(typed: typed, limit: limit)
    }
}
