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

    /// Forwards to `Shide.forwardDraft(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The forward draft.
    public func forwardDraft(messageId: UInt64) throws -> DraftInfo {
        try core.forwardDraft(messageId: messageId)
    }

    /// Forwards to `Shide.renderQuoted(html:forwardOf:)`.
    ///
    /// - Parameters:
    ///   - html: The quoted HTML fragment.
    ///   - forwardOf: The forwarded message, if known.
    /// - Returns: The document to show.
    /// - Throws: `ShideError` on failure.
    public func renderQuoted(html: String, forwardOf: UInt64?) throws -> QuotedDocument {
        try core.renderQuoted(html: html, forwardOf: forwardOf)
    }

    /// Forwards to the core's `senderLogoDomain(email:)`.
    ///
    /// - Parameter email: The sender's address.
    /// - Returns: The lookup domain, or `nil` for a person's provider.
    public func logoDomain(email: String) -> String? {
        senderLogoDomain(email: email)
    }

    /// Forwards to `Shide.senderLogo(domain:)`.
    ///
    /// - Parameter domain: The domain.
    /// - Returns: The cached logo and whether a lookup is due.
    public func senderLogo(domain: String) throws -> SenderLogoState {
        try core.senderLogo(domain: domain)
    }

    /// Forwards to `Shide.fetchSenderLogo(domain:skipBimi:)`.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - skipBimi: Take the favicon instead of BIMI.
    /// - Returns: The logo, or `nil`.
    public func fetchSenderLogo(domain: String, skipBimi: Bool) throws -> SenderLogo? {
        try core.fetchSenderLogo(domain: domain, skipBimi: skipBimi)
    }

    /// Forwards to `Shide.refreshTrackerList()`.
    ///
    /// - Returns: The outcome.
    public func refreshTrackerList() -> TrackerListRefresh {
        core.refreshTrackerList()
    }

    /// Forwards to `Shide.embedStep(maxMessages:)`.
    ///
    /// - Parameter maxMessages: The most messages to index.
    /// - Returns: What was indexed and what is left.
    public func embedStep(maxMessages: UInt32) throws -> EmbedProgress {
        try core.embedStep(maxMessages: maxMessages)
    }

    /// Forwards to `Shide.trackerListInfo()`.
    ///
    /// - Returns: The list in use.
    public func trackerListInfo() throws -> TrackerListInfo {
        try core.trackerListInfo()
    }

    /// Forwards to `Shide.storeSenderLogo(domain:mime:bytes:)`.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - mime: The image type.
    ///   - bytes: The image.
    public func storeSenderLogo(domain: String, mime: String, bytes: Data) throws {
        try core.storeSenderLogo(domain: domain, mime: mime, bytes: bytes)
    }

    /// Forwards to `Shide.remoteSenders()`.
    ///
    /// - Returns: The always-allowed senders, sorted.
    public func remoteSenders() throws -> [String] {
        try core.remoteSenders()
    }

    /// Forwards to `Shide.updateAccount(accountId:displayName:signature:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - displayName: The display name.
    ///   - signature: The signature.
    public func updateAccount(accountId: Int64, displayName: String, signature: String) throws {
        try core.updateAccount(accountId: accountId, displayName: displayName, signature: signature)
    }

    /// Forwards to `Shide.removeAccount(accountId:)`.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: Messages deleted.
    public func removeAccount(accountId: Int64) throws -> UInt64 {
        try core.removeAccount(accountId: accountId)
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

    /// Forwards to `Shide.searchSorted(query:sort:utcOffsetSeconds:offset:limit:)`.
    ///
    /// - Returns: One window of hits.
    public func searchSorted(
        query: String, sort: SearchSort, utcOffsetSeconds: Int32, offset: UInt32, limit: UInt32
    ) throws -> SearchResults {
        try core.searchSorted(query: query, sort: sort, utcOffsetSeconds: utcOffsetSeconds, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.renderMessage(messageId:allowRemote:)`.
    ///
    /// - Returns: The rendered body.
    public func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody {
        try core.renderMessage(messageId: messageId, allowRemote: allowRemote)
    }

    /// Forwards to `Shide.renderMessageHighlighted(messageId:allowRemote:terms:)`.
    ///
    /// - Returns: The document with the matched words marked.
    public func renderMessageHighlighted(messageId: UInt64, allowRemote: Bool, terms: [String]) throws -> RenderedBody {
        try core.renderMessageHighlighted(messageId: messageId, allowRemote: allowRemote, terms: terms)
    }

    /// Forwards to `Shide.setRemoteSender(address:always:)`.
    ///
    /// - Parameters:
    ///   - address: The sender's address.
    ///   - always: Whether its remote content always loads.
    public func setRemoteSender(address: String, always: Bool) throws {
        try core.setRemoteSender(address: address, always: always)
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

    /// Forwards to `Shide.sync(accountId:secret:)`.
    ///
    /// - Returns: The round's summary.
    public func sync(accountId: Int64, secret: String) throws -> SyncSummary {
        try core.sync(accountId: accountId, secret: secret)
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

    /// Forwards to `Shide.send(draft:savedDraftId:undoSeconds:)`.
    ///
    /// - Returns: The outbox id.
    public func send(draft: DraftInfo, savedDraftId: Int64?, undoSeconds: UInt32) throws -> Int64 {
        try core.send(draft: draft, savedDraftId: savedDraftId, undoSeconds: undoSeconds)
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

    /// Forwards to `Shide.mailboxConversations`.
    ///
    /// - Returns: The conversation rows.
    public func mailboxConversations(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.mailboxConversations(mailboxId: mailboxId, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.smartConversations`.
    ///
    /// - Returns: The conversation rows.
    public func smartConversations(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.smartConversations(kind: kind, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.threadMessages`.
    ///
    /// - Returns: The thread's messages, oldest first.
    public func threadMessages(threadId: Int64, openedMessage: UInt64?) throws -> [MessageRow] {
        try core.threadMessages(threadId: threadId, openedMessage: openedMessage)
    }

    /// Forwards to `Shide.archiveThread`.
    ///
    /// - Returns: The action ids.
    public func archiveThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try core.archiveThread(mailboxId: mailboxId, threadId: threadId)
    }

    /// Forwards to `Shide.trashThread`.
    ///
    /// - Returns: The action ids.
    public func trashThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try core.trashThread(mailboxId: mailboxId, threadId: threadId)
    }

    /// Forwards to `Shide.setThreadRead`.
    ///
    /// - Returns: The action ids.
    public func setThreadRead(mailboxId: Int64, threadId: Int64, read: Bool) throws -> [Int64] {
        try core.setThreadRead(mailboxId: mailboxId, threadId: threadId, read: read)
    }

    /// Forwards to `Shide.undoAll`.
    ///
    /// - Returns: Whether every action was undone.
    public func undoAll(actionIds: [Int64]) throws -> Bool {
        try core.undoAll(actionIds: actionIds)
    }

    /// Forwards to `Shide.saveDraft`.
    ///
    /// - Returns: The draft id.
    public func saveDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64 {
        try core.saveDraft(draftId: draftId, draft: draft)
    }

    /// Forwards to `Shide.drafts`.
    ///
    /// - Returns: The saved drafts.
    public func drafts() throws -> [DraftEntry] {
        try core.drafts()
    }

    /// Forwards to `Shide.loadDraft`.
    ///
    /// - Returns: The draft.
    public func loadDraft(draftId: Int64) throws -> DraftInfo {
        try core.loadDraft(draftId: draftId)
    }

    /// Forwards to `Shide.setDraftForwardOf`.
    ///
    /// - Parameters:
    ///   - draftId: The saved draft.
    ///   - messageId: The forwarded message, or `nil` to clear the link.
    public func setDraftForwardOf(draftId: Int64, messageId: UInt64?) throws {
        try core.setDraftForwardOf(draftId: draftId, messageId: messageId)
    }

    /// Forwards to `Shide.deleteDraft`.
    ///
    /// - Returns: Whether it existed.
    public func deleteDraft(draftId: Int64) throws -> Bool {
        try core.deleteDraft(draftId: draftId)
    }

    /// Forwards to the bridge's `guessServers(email:)`.
    ///
    /// - Returns: The guessed servers.
    public func guessServers(email: String) -> ServerInfo {
        ShideCore.guessServers(email: email)
    }

    /// Forwards to the bridge's `googleServers()`.
    ///
    /// - Returns: Gmail's servers.
    public func googleServers() -> ServerInfo {
        ShideCore.googleServers()
    }

    /// Forwards to `Shide.checkLogin(servers:username:secret:auth:)`.
    public func checkLogin(servers: ServerInfo, username: String, secret: String, auth: AuthMethod) throws {
        try core.checkLogin(servers: servers, username: username, secret: secret, auth: auth)
    }

    /// Forwards to `Shide.addAccount(email:username:displayName:servers:auth:)`.
    ///
    /// - Returns: The account id.
    public func addAccount(
        email: String, username: String, displayName: String, servers: ServerInfo, auth: AuthMethod
    ) throws -> Int64 {
        try core.addAccount(email: email, username: username, displayName: displayName, servers: servers, auth: auth)
    }

    /// Forwards to `Shide.setObserver(observer:)`.
    public func setObserver(observer: CoreObserver?) {
        core.setObserver(observer: observer)
    }

    /// Forwards to `Shide.startPush(accountId:secret:)`.
    public func startPush(accountId: Int64, secret: String) throws {
        try core.startPush(accountId: accountId, secret: secret)
    }

    /// Forwards to `Shide.googleSignInAvailable()`.
    ///
    /// - Returns: Whether a Google OAuth client is configured.
    public func googleSignInAvailable() -> Bool {
        core.googleSignInAvailable()
    }

    /// Forwards to `Shide.signInWithGoogle(loginHint:opener:)`.
    ///
    /// - Returns: The refresh token.
    public func signInWithGoogle(loginHint: String, opener: UrlOpener) throws -> String {
        try core.signInWithGoogle(loginHint: loginHint, opener: opener)
    }

    /// Forwards to `Shide.stopPush(accountId:)`.
    public func stopPush(accountId: Int64) {
        core.stopPush(accountId: accountId)
    }

    /// Forwards to `Shide.refreshPush(accountId:)`.
    public func refreshPush(accountId: Int64) -> Bool {
        core.refreshPush(accountId: accountId)
    }

    /// Forwards to `Shide.mailboxesConversations(mailboxIds:offset:limit:)`.
    ///
    /// - Parameters:
    ///   - mailboxIds: The mailboxes.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows.
    public func mailboxesConversations(mailboxIds: [Int64], offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.mailboxesConversations(mailboxIds: mailboxIds, offset: offset, limit: limit)
    }

    /// Forwards to `Shide.addSenderAddress(accountId:email:displayName:)`.
    ///
    /// - Returns: `false` for the account's own address.
    public func addSenderAddress(accountId: Int64, email: String, displayName: String) throws -> Bool {
        try core.addSenderAddress(accountId: accountId, email: email, displayName: displayName)
    }

    /// Forwards to `Shide.removeSenderAddress(accountId:email:)`.
    ///
    /// - Returns: Whether it was removed.
    public func removeSenderAddress(accountId: Int64, email: String) throws -> Bool {
        try core.removeSenderAddress(accountId: accountId, email: email)
    }

    /// Forwards to `Shide.setDefaultSender(accountId:email:)`.
    public func setDefaultSender(accountId: Int64, email: String) throws {
        try core.setDefaultSender(accountId: accountId, email: email)
    }

    /// Forwards to `Shide.moveThreadTo(mailboxId:threadId:destinationId:)`.
    ///
    /// - Returns: The action ids.
    public func moveThreadTo(mailboxId: Int64, threadId: Int64, destinationId: Int64) throws -> [Int64] {
        try core.moveThreadTo(mailboxId: mailboxId, threadId: threadId, destinationId: destinationId)
    }

    /// Forwards to `Shide.waitingOutbox()`.
    ///
    /// - Returns: The entries.
    public func waitingOutbox() throws -> [OutboxEntry] {
        try core.waitingOutbox()
    }

    /// Forwards to `Shide.outgoingMessage(outboxId:)`.
    ///
    /// - Returns: The message, or `nil`.
    public func outgoingMessage(outboxId: Int64) throws -> OutgoingMessage? {
        try core.outgoingMessage(outboxId: outboxId)
    }

    /// Forwards to `Shide.outgoingInlineImage(outboxId:contentId:)`.
    ///
    /// - Returns: The image, if any.
    public func outgoingInlineImage(outboxId: Int64, contentId: String) throws -> InlineImage? {
        try core.outgoingInlineImage(outboxId: outboxId, contentId: contentId)
    }

    /// Forwards to `Shide.outgoingAttachment(outboxId:index:)`.
    ///
    /// - Returns: The file, if any.
    public func outgoingAttachment(outboxId: Int64, index: UInt32) throws -> AttachmentFile? {
        try core.outgoingAttachment(outboxId: outboxId, index: index)
    }

    /// Forwards to `Shide.retrySend(outboxId:)`.
    ///
    /// - Returns: Whether it was waiting.
    public func retrySend(outboxId: Int64) throws -> Bool {
        try core.retrySend(outboxId: outboxId)
    }

    /// Forwards to `Shide.threadOutgoing(threadId:)`.
    ///
    /// - Parameter threadId: The thread.
    /// - Returns: Its waiting replies and forwards, oldest first.
    public func threadOutgoing(threadId: Int64) throws -> [OutboxEntry] {
        try core.threadOutgoing(threadId: threadId)
    }

    /// Forwards to `Shide.outgoingThread(outboxId:)`.
    ///
    /// - Parameter outboxId: The message.
    /// - Returns: Its thread, if any.
    public func outgoingThread(outboxId: Int64) throws -> Int64? {
        try core.outgoingThread(outboxId: outboxId)
    }

    /// Forwards to `Shide.outgoingToDraft(outboxId:)`.
    ///
    /// - Returns: The saved draft id, or `nil`.
    public func outgoingToDraft(outboxId: Int64) throws -> Int64? {
        try core.outgoingToDraft(outboxId: outboxId)
    }

    /// Forwards to `Shide.deliver(accountId:secret:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its secret.
    /// - Returns: What was sent and applied.
    public func deliver(accountId: Int64, secret: String) throws -> DeliverySummary {
        try core.deliver(accountId: accountId, secret: secret)
    }

    /// Forwards to `Shide.draftForMessage(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The saved draft id, or `nil` when it is not a draft.
    public func draftForMessage(messageId: UInt64) throws -> Int64? {
        try core.draftForMessage(messageId: messageId)
    }

    /// Forwards to `Shide.accountServers(accountId:)`.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The servers, or `nil` without an IMAP server.
    public func accountServers(accountId: Int64) throws -> ServerInfo? {
        try core.accountServers(accountId: accountId)
    }

    /// Forwards to `Shide.storageStats()`.
    ///
    /// - Returns: The statistics.
    public func storageStats() throws -> StorageStats {
        try core.storageStats()
    }

    /// Forwards to `Shide.messageCounts()`.
    ///
    /// - Returns: The counts.
    public func messageCounts() throws -> MessageCounts {
        try core.messageCounts()
    }

    /// Forwards to `Shide.latestMessageId()`.
    ///
    /// - Returns: The highest stored message id.
    public func latestMessageId() throws -> UInt64 {
        try core.latestMessageId()
    }

    /// Forwards to `Shide.inboxMessagesAfter(accountId:afterMessageId:limit:)`.
    ///
    /// - Returns: The inbox rows stored after the mark.
    public func inboxMessagesAfter(accountId: Int64, afterMessageId: UInt64, limit: UInt32) throws -> [MessageRow] {
        try core.inboxMessagesAfter(accountId: accountId, afterMessageId: afterMessageId, limit: limit)
    }

    /// Forwards to `Shide.messageRow(messageId:)`.
    ///
    /// - Returns: The row, or `nil` when the message is gone.
    public func messageRow(messageId: UInt64) throws -> MessageRow? {
        try core.messageRow(messageId: messageId)
    }

    /// Forwards to `Shide.systemSearchToken()`.
    ///
    /// - Returns: The token, if any.
    public func systemSearchToken() throws -> String? {
        try core.systemSearchToken()
    }

    /// Forwards to `Shide.resetSystemSearch(token:)`.
    ///
    /// - Parameter token: The new token, or `nil` when the feed is off.
    public func resetSystemSearch(token: String?) throws {
        try core.resetSystemSearch(token: token)
    }

    /// Forwards to `Shide.systemSearchBatch(limit:)`.
    ///
    /// - Returns: The next messages to index.
    public func systemSearchBatch(limit: UInt32) throws -> [SystemSearchMessage] {
        try core.systemSearchBatch(limit: limit)
    }

    /// Forwards to `Shide.markSystemSearchListed(messageIds:)`.
    ///
    /// - Parameter messageIds: The indexed messages.
    public func markSystemSearchListed(messageIds: [UInt64]) throws {
        try core.markSystemSearchListed(messageIds: messageIds)
    }

    /// Forwards to `Shide.systemSearchRemoved(limit:)`.
    ///
    /// - Returns: The next ids to drop.
    public func systemSearchRemoved(limit: UInt32) throws -> [UInt64] {
        try core.systemSearchRemoved(limit: limit)
    }

    /// Forwards to `Shide.forgetSystemSearchRemoved(messageIds:)`.
    ///
    /// - Parameter messageIds: The dropped messages.
    public func forgetSystemSearchRemoved(messageIds: [UInt64]) throws {
        try core.forgetSystemSearchRemoved(messageIds: messageIds)
    }
}
