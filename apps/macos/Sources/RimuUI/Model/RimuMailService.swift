import Foundation
import RimuCore

/// `MailService` over the real Rust core.
///
/// A thin forwarder: each method calls the matching blocking bridge method.
/// Callers keep these calls off the main thread.
public final class RimuMailService: MailService {
    /// The bridge object; thread-safe on the Rust side.
    let core: Rimu
    /// The core's data directory, where its automatic backups are; `nil` when not known.
    let dataDirectory: URL?
    /// Whether calls that need the network are made; a snapshot run makes none.
    let usesNetwork: Bool

    /// Wrap an already opened core.
    ///
    /// - Parameters:
    ///   - core: The bridge object.
    ///   - dataDirectory: Its data directory, if known.
    ///   - usesNetwork: Whether calls that need the network are made.
    public init(core: Rimu, dataDirectory: URL? = nil, usesNetwork: Bool = true) {
        self.core = core
        self.dataDirectory = dataDirectory
        self.usesNetwork = usesNetwork
    }

    /// Open the core in a data directory. Blocks; call off the main thread.
    ///
    /// - Parameters:
    ///   - dataDirectory: The data directory (created if missing).
    ///   - semantic: Whether the core can search by meaning (it does only
    ///     while the model is on disk and `setSearchByMeaning` says so).
    ///   - usesNetwork: Whether calls that need the network are made. If not,
    ///     they fail with `RimuError.Network` or find nothing, except the
    ///     download of a translation model.
    /// - Returns: The service.
    /// - Throws: `OpenError`, by what can be done about it.
    public static func open(dataDirectory: URL, semantic: Bool, usesNetwork: Bool = true) throws -> RimuMailService {
        RimuMailService(
            core: try Rimu.openChecked(dataDir: dataDirectory.path, semantic: semantic), dataDirectory: dataDirectory,
            usesNetwork: usesNetwork)
    }

    /// Refuse a call that needs the network where none may be used.
    ///
    /// - Throws: `RimuError.Network` in a snapshot run.
    func checkNetworkIsAllowed() throws {
        guard usesNetwork else {
            throw RimuError.Network(message: "a snapshot run does not use the network")
        }
    }

    /// Forwards to `Rimu.accounts()`.
    ///
    /// - Returns: All accounts.
    public func accounts() throws -> [AccountInfo] {
        try core.accounts()
    }

    /// Forwards to `Rimu.forwardDraft(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The forward draft.
    public func forwardDraft(messageId: UInt64) throws -> DraftInfo {
        try core.forwardDraft(messageId: messageId)
    }

    /// Forwards to `Rimu.renderQuoted(html:forwardOf:)`.
    ///
    /// - Parameters:
    ///   - html: The quoted HTML fragment.
    ///   - forwardOf: The forwarded or answered message, if known.
    /// - Returns: The document to show.
    /// - Throws: `RimuError` on failure.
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

    /// Forwards to `Rimu.isSenderVerified(messageId:)`.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: Whether the provider vouches for its sender.
    public func isSenderVerified(messageID: UInt64) throws -> Bool {
        try core.isSenderVerified(messageId: messageID)
    }

    /// Forwards to `Rimu.senderLogo(domain:)`.
    ///
    /// - Parameter domain: The domain.
    /// - Returns: The cached logo and whether a lookup is due.
    public func senderLogo(domain: String) throws -> SenderLogoState {
        try core.senderLogo(domain: domain)
    }

    /// Forwards to `Rimu.fetchSenderLogo(domain:skipBimi:)`.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - skipBimi: Take the favicon instead of BIMI.
    /// - Returns: The logo, or `nil`.
    public func fetchSenderLogo(domain: String, skipBimi: Bool) throws -> SenderLogo? {
        try checkNetworkIsAllowed()
        return try core.fetchSenderLogo(domain: domain, skipBimi: skipBimi)
    }

    /// Forwards to `Rimu.refreshTrackerList()`.
    ///
    /// - Returns: The outcome.
    public func refreshTrackerList() -> TrackerListRefresh {
        usesNetwork ? core.refreshTrackerList() : .notConfigured
    }

    /// Forwards to `Rimu.embedStep(maxMessages:)`.
    ///
    /// - Parameter maxMessages: The most messages to index.
    /// - Returns: What was indexed and what is left.
    public func embedStep(maxMessages: UInt32) throws -> EmbedProgress {
        try core.embedStep(maxMessages: maxMessages)
    }

    /// Forwards to `Rimu.recognizeScansStep(recognizer:maxFiles:)`.
    ///
    /// - Parameters:
    ///   - recognizer: Reads the files.
    ///   - maxFiles: The most files to look at.
    /// - Returns: What was looked at and what is left.
    public func recognizeScansStep(recognizer: any TextRecognizer, maxFiles: UInt32) throws -> ScanProgress {
        try core.recognizeScansStep(recognizer: recognizer, maxFiles: maxFiles)
    }

    /// Forwards to `Rimu.searchModelReady()`.
    ///
    /// - Returns: Whether the model is complete on disk.
    public func searchModelReady() -> Bool {
        core.searchModelReady()
    }

    /// Forwards to `Rimu.searchModelSize()`.
    ///
    /// - Returns: The model's size in bytes.
    public func searchModelSize() -> UInt64 {
        core.searchModelSize()
    }

    /// Forwards to `Rimu.downloadSearchModel(listener:)`.
    ///
    /// - Parameter progress: Called with the bytes on disk and the model's size.
    /// - Returns: How the download ended.
    /// - Throws: `RimuError` when it failed or one is already running.
    public func downloadSearchModel(progress: @escaping @Sendable (UInt64, UInt64) -> Void) throws -> SearchModelDownload {
        try checkNetworkIsAllowed()
        return try core.downloadSearchModel(listener: SearchModelProgressListener(progress: progress))
    }

    /// Forwards to `Rimu.stopSearchModelDownload()`.
    public func stopSearchModelDownload() {
        core.stopSearchModelDownload()
    }

    /// Forwards to `Rimu.setSearchByMeaning(enabled:)`.
    ///
    /// - Parameter enabled: Whether the user wants it.
    /// - Returns: Whether search by meaning is on afterwards.
    public func setSearchByMeaning(enabled: Bool) -> Bool {
        core.setSearchByMeaning(enabled: enabled)
    }

    /// Forwards to `Rimu.searchByMeaning()`.
    ///
    /// - Returns: Whether the core searches by meaning right now.
    public func searchByMeaning() -> Bool {
        core.searchByMeaning()
    }

    /// Forwards to `Rimu.trackerListInfo()`.
    ///
    /// - Returns: The list in use.
    public func trackerListInfo() throws -> TrackerListInfo {
        try core.trackerListInfo()
    }

    /// Forwards to `Rimu.storeSenderLogo(domain:mime:bytes:)`.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - mime: The image type.
    ///   - bytes: The image.
    public func storeSenderLogo(domain: String, mime: String, bytes: Data) throws {
        try core.storeSenderLogo(domain: domain, mime: mime, bytes: bytes)
    }

    /// Forwards to `Rimu.remoteSenders()`.
    ///
    /// - Returns: The always-allowed senders, sorted.
    public func remoteSenders() throws -> [String] {
        try core.remoteSenders()
    }

    /// Forwards to `Rimu.setAccountLabel(accountId:label:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - label: The label.
    public func setAccountLabel(accountId: Int64, label: String) throws {
        try core.setAccountLabel(accountId: accountId, label: label)
    }

    /// Forwards to `Rimu.updateAccount(accountId:displayName:signature:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - displayName: The display name.
    ///   - signature: The signature.
    public func updateAccount(accountId: Int64, displayName: String, signature: String) throws {
        try core.updateAccount(accountId: accountId, displayName: displayName, signature: signature)
    }

    /// Forwards to `Rimu.setSignatureOptions(accountId:options:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - options: Its signature choices.
    public func setSignatureOptions(accountId: Int64, options: SignatureChoices) throws {
        try core.setSignatureOptions(accountId: accountId, options: options)
    }

    /// Forwards to `Rimu.removeAccount(accountId:keptDrafts:deletedDrafts:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - keptDrafts: The saved drafts that stay.
    ///   - deletedDrafts: Those the user chose to delete.
    /// - Returns: Messages deleted, the saved drafts that stay, and what was in the outbox and not sent.
    public func removeAccount(accountId: Int64, keptDrafts: [Int64], deletedDrafts: [Int64]) throws -> RemovedAccount {
        try core.removeAccount(accountId: accountId, keptDrafts: keptDrafts, deletedDrafts: deletedDrafts)
    }

    /// Forwards to `Rimu.leftDrafts`.
    ///
    /// - Returns: The drafts without an account.
    public func leftDrafts() throws -> [LeftDraft] {
        try core.leftDrafts()
    }

    /// Forwards to `Rimu.keepLeftDraft`.
    ///
    /// - Parameters:
    ///   - draftId: Its id, or `nil` for a new one.
    ///   - draft: The draft.
    /// - Returns: Its id.
    public func keepLeftDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64 {
        try core.keepLeftDraft(draftId: draftId, draft: draft)
    }

    /// Forwards to `Rimu.mailboxes(accountId:)`.
    ///
    /// - Returns: The account's mailboxes.
    public func mailboxes(accountId: Int64) throws -> [MailboxInfo] {
        try core.mailboxes(accountId: accountId)
    }

    /// Forwards to `Rimu.messages(mailboxId:offset:limit:)`.
    ///
    /// - Returns: One window of rows.
    public func messages(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.messages(mailboxId: mailboxId, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.searchSorted(query:sort:utcOffsetSeconds:offset:limit:)`.
    ///
    /// - Returns: One window of hits.
    public func searchSorted(
        query: String, sort: SearchSort, utcOffsetSeconds: Int32, offset: UInt32, limit: UInt32
    ) throws -> SearchResults {
        try core.searchSorted(query: query, sort: sort, utcOffsetSeconds: utcOffsetSeconds, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.searchAmong(query:sort:utcOffsetSeconds:messageIds:assumed:)`.
    ///
    /// - Returns: The rows of those found.
    public func searchAmong(
        query: String, sort: SearchSort, utcOffsetSeconds: Int32, messageIds: [UInt64], assumed: [AssumedFlags]
    ) throws -> [MessageRow] {
        try core.searchAmong(
            query: query, sort: sort, utcOffsetSeconds: utcOffsetSeconds, messageIds: messageIds, assumed: assumed)
    }

    /// Forwards to `Rimu.renderMessage(messageId:allowRemote:)`.
    ///
    /// - Returns: The rendered body.
    public func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody {
        try core.renderMessage(messageId: messageId, allowRemote: allowRemote)
    }

    /// Forwards to `Rimu.renderMessageHighlighted(messageId:allowRemote:terms:)`.
    ///
    /// - Returns: The document with the matched words marked.
    public func renderMessageHighlighted(messageId: UInt64, allowRemote: Bool, terms: [String]) throws -> RenderedBody {
        try core.renderMessageHighlighted(messageId: messageId, allowRemote: allowRemote, terms: terms)
    }

    /// Forwards to `Rimu.renderMessageLaidOut(messageId:allowRemote:terms:layout:)`.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads for this rendering.
    ///   - terms: The words of a search to mark.
    ///   - layout: As sent or simplified.
    /// - Returns: The document and what was found.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    public func renderMessageLaidOut(
        messageId: UInt64, allowRemote: Bool, terms: [String], layout: MessageLayout
    ) throws -> RenderedBody {
        try core.renderMessageLaidOut(messageId: messageId, allowRemote: allowRemote, terms: terms, layout: layout)
    }

    /// Forwards to `Rimu.setRemoteSender(address:always:)`.
    ///
    /// - Parameters:
    ///   - address: The sender's address.
    ///   - always: Whether its remote content always loads.
    public func setRemoteSender(address: String, always: Bool) throws {
        try core.setRemoteSender(address: address, always: always)
    }

    /// Forwards to `Rimu.inlineImage(messageId:contentId:)`.
    ///
    /// - Returns: The image or `nil`.
    public func inlineImage(messageId: UInt64, contentId: String) throws -> InlineImage? {
        try core.inlineImage(messageId: messageId, contentId: contentId)
    }

    /// Forwards to `Rimu.setRead(mailboxId:messageId:read:)`.
    ///
    /// - Returns: The action id or `nil`.
    public func setRead(mailboxId: Int64, messageId: UInt64, read: Bool) throws -> Int64? {
        try core.setRead(mailboxId: mailboxId, messageId: messageId, read: read)
    }

    /// Forwards to `Rimu.setStarred(mailboxId:messageId:starred:)`.
    ///
    /// - Returns: The action id or `nil`.
    public func setStarred(mailboxId: Int64, messageId: UInt64, starred: Bool) throws -> Int64? {
        try core.setStarred(mailboxId: mailboxId, messageId: messageId, starred: starred)
    }

    /// Forwards to `Rimu.archive(mailboxId:messageId:)`.
    ///
    /// - Returns: The action id.
    public func archive(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try core.archive(mailboxId: mailboxId, messageId: messageId)
    }

    /// Forwards to `Rimu.trash(mailboxId:messageId:)`.
    ///
    /// - Returns: The action id.
    public func trash(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try core.trash(mailboxId: mailboxId, messageId: messageId)
    }

    /// Forwards to `Rimu.undo(actionId:)`.
    ///
    /// - Returns: Whether the action was undone.
    public func undo(actionId: Int64) throws -> Bool {
        try core.undo(actionId: actionId)
    }

    /// Forwards to `Rimu.sync(accountId:secret:)`.
    ///
    /// - Returns: The round's summary.
    public func sync(accountId: Int64, secret: String) throws -> SyncSummary {
        try checkNetworkIsAllowed()
        return try core.sync(accountId: accountId, secret: secret)
    }

    /// Forwards to `Rimu.messageDetails(messageId:)`.
    ///
    /// - Returns: The message's header details.
    public func messageDetails(messageId: UInt64) throws -> MessageDetailsInfo {
        try core.messageDetails(messageId: messageId)
    }

    /// Forwards to `Rimu.replyDraft(messageId:replyAll:)`.
    ///
    /// - Returns: The reply draft.
    public func replyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo {
        try core.replyDraft(messageId: messageId, replyAll: replyAll)
    }

    /// Forwards to `Rimu.previewMarkdown(markdown:)`.
    ///
    /// - Returns: The preview document.
    public func previewMarkdown(markdown: String) -> String {
        core.previewMarkdown(markdown: markdown)
    }

    /// Forwards to `Rimu.send(draft:savedDraftId:undoSeconds:)`.
    ///
    /// - Returns: The outbox id.
    public func send(draft: DraftInfo, savedDraftId: Int64?, undoSeconds: UInt32) throws -> Int64 {
        try core.send(draft: draft, savedDraftId: savedDraftId, undoSeconds: undoSeconds)
    }

    /// Forwards to `Rimu.cancelSend(outboxId:)`.
    ///
    /// - Returns: Whether the message was taken back.
    public func cancelSend(outboxId: Int64) throws -> Bool {
        try core.cancelSend(outboxId: outboxId)
    }

    /// Forwards to `Rimu.outbox(accountId:)`.
    ///
    /// - Returns: The account's outbox entries.
    public func outbox(accountId: Int64) throws -> [OutboxEntry] {
        try core.outbox(accountId: accountId)
    }

    /// Forwards to `Rimu.smartMailboxes()`.
    ///
    /// - Returns: The smart mailboxes with counts.
    public func smartMailboxes() throws -> [SmartMailboxInfo] {
        try core.smartMailboxes()
    }

    /// Forwards to `Rimu.smartMessages(kind:offset:limit:)`.
    ///
    /// - Returns: One window of rows.
    public func smartMessages(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.smartMessages(kind: kind, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.attachment(messageId:index:)`.
    ///
    /// - Returns: The attachment file or `nil`.
    public func attachment(messageId: UInt64, index: UInt32) throws -> AttachmentFile? {
        try core.attachment(messageId: messageId, index: index)
    }

    /// Forwards to `Rimu.suggestRecipients(typed:limit:)`.
    ///
    /// - Returns: The suggested people.
    public func suggestRecipients(typed: String, limit: UInt32) throws -> [Person] {
        try core.suggestRecipients(typed: typed, limit: limit)
    }

    /// Forwards to `Rimu.contactDetails(email:)`.
    ///
    /// - Returns: The details or `nil`.
    public func contactDetails(email: String) throws -> ContactDetails? {
        try core.contactDetails(email: email)
    }

    /// Forwards to `Rimu.mailboxConversations`.
    ///
    /// - Returns: The conversation rows.
    public func mailboxConversations(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.mailboxConversations(mailboxId: mailboxId, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.smartConversations`.
    ///
    /// - Returns: The conversation rows.
    public func smartConversations(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.smartConversations(kind: kind, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.threadMessages`.
    ///
    /// - Returns: The thread's messages, oldest first.
    public func threadMessages(threadId: Int64, openedMessage: UInt64?, openedFrom: Int64?) throws -> [MessageRow] {
        try core.threadMessages(threadId: threadId, openedMessage: openedMessage, openedFrom: openedFrom)
    }

    /// Forwards to `Rimu.archiveThread`.
    ///
    /// - Returns: The action ids.
    public func archiveThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try core.archiveThread(mailboxId: mailboxId, threadId: threadId)
    }

    /// Forwards to `Rimu.blockedSenders()`.
    ///
    /// - Returns: The blocked addresses.
    public func blockedSenders() throws -> [String] {
        try core.blockedSenders().map(\.address)
    }

    /// Forwards to `Rimu.setSenderBlocked(address:blocked:)`.
    public func setSenderBlocked(address: String, blocked: Bool) throws {
        try core.setSenderBlocked(address: address, blocked: blocked)
    }

    /// Forwards to `Rimu.snoozeThread(threadId:until:)`.
    public func snoozeThread(threadId: Int64, until: Int64) throws {
        try core.snoozeThread(threadId: threadId, until: until)
    }

    /// Forwards to `Rimu.unsnoozeThread(threadId:)`.
    public func unsnoozeThread(threadId: Int64) throws -> Int64? {
        try core.unsnoozeThread(threadId: threadId)
    }

    /// Forwards to `Rimu.returnDueSnoozes()`.
    public func returnDueSnoozes() throws -> [MessageRow] {
        try core.returnDueSnoozes()
    }

    /// Forwards to `Rimu.nextSnoozeDue()`.
    public func nextSnoozeDue() throws -> Int64? {
        try core.nextSnoozeDue()
    }

    /// Forwards to `Rimu.clearReturned(threadId:)`.
    public func clearReturned(threadId: Int64) throws {
        try core.clearReturned(threadId: threadId)
    }

    /// Forwards to `Rimu.sendScheduled(draft:savedDraftId:sendAt:)`.
    public func sendScheduled(draft: DraftInfo, savedDraftId: Int64?, sendAt: Int64) throws -> Int64 {
        try core.sendScheduled(draft: draft, savedDraftId: savedDraftId, sendAt: sendAt)
    }

    /// Forwards to `Rimu.sendNow(outboxId:)`.
    public func sendNow(outboxId: Int64) throws -> Bool {
        try core.sendNow(outboxId: outboxId)
    }

    /// Forwards to `Rimu.nextOutgoingDue()`.
    public func nextOutgoingDue() throws -> Int64? {
        try core.nextOutgoingDue()
    }

    /// Forwards to `Rimu.unsubscribeOffer(messageId:)`.
    public func unsubscribeOffer(messageId: UInt64) throws -> UnsubscribeOffer? {
        try core.unsubscribeOffer(messageId: messageId)
    }

    /// Forwards to `Rimu.unsubscribeOneClick(messageId:)`.
    public func unsubscribeOneClick(messageId: UInt64) throws {
        try checkNetworkIsAllowed()
        try core.unsubscribeOneClick(messageId: messageId)
    }

    /// Forwards to `Rimu.unsubscribeEmail(messageId:undoSeconds:)`.
    public func unsubscribeEmail(messageId: UInt64, undoSeconds: UInt32) throws -> Int64 {
        try core.unsubscribeEmail(messageId: messageId, undoSeconds: undoSeconds)
    }

    /// Forwards to `Rimu.setUnsubscribeRequested(address:requested:)`.
    public func setUnsubscribeRequested(address: String, requested: Bool) throws {
        try core.setUnsubscribeRequested(address: address, requested: requested)
    }

    /// Forwards to `Rimu.unsubscribeRequestedSenders()`.
    public func unsubscribeRequestedSenders() throws -> [String] {
        try core.unsubscribeRequestedSenders()
    }

    // MARK: Calendar invites

    /// Forwards to `Rimu.inviteCard(messageId:)`.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The invitation's card, or `nil` when the message has none to show.
    public func inviteCard(messageID: UInt64) throws -> InviteCard? {
        try core.inviteCard(messageId: messageID).map(InviteBridge.card)
    }

    /// Forwards to `Rimu.answerInvite(messageId:answer:undoSeconds:)`.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - answer: The answer.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: The queued reply and the answer it replaced.
    public func answerInvite(messageID: UInt64, answer: InviteAnswer, undoSeconds: UInt32) throws -> InviteReply {
        let reply: RimuCore.InviteReply = try core.answerInvite(
            messageId: messageID, answer: InviteBridge.coreAnswer(answer), undoSeconds: undoSeconds)
        return InviteReply(
            outboxID: reply.outboxId, organizerName: reply.organizerName, previous: reply.previous.map(InviteBridge.stored))
    }

    /// Forwards to `Rimu.undoInviteAnswer(messageId:outboxId:previous:)`.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - outboxID: The queued reply.
    ///   - previous: The answer to put back, or `nil` for none.
    /// - Returns: Whether it was undone.
    public func undoInviteAnswer(messageID: UInt64, outboxID: Int64, previous: StoredInviteAnswer?) throws -> Bool {
        try core.undoInviteAnswer(
            messageId: messageID, outboxId: outboxID, previous: previous.map(InviteBridge.coreStored))
    }

    /// Forwards to `Rimu.inviteIcs(messageId:)`.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The invitation's iCalendar bytes, or `nil` when there is no card.
    public func inviteICS(messageID: UInt64) throws -> Data? {
        try core.inviteIcs(messageId: messageID)
    }

    /// Forwards to `Rimu.spam(mailboxId:messageId:)`.
    ///
    /// - Returns: The undoable action id.
    public func spam(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try core.spam(mailboxId: mailboxId, messageId: messageId)
    }

    /// Forwards to `Rimu.notSpam(mailboxId:messageId:)`.
    ///
    /// - Returns: The undoable action id.
    public func notSpam(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try core.notSpam(mailboxId: mailboxId, messageId: messageId)
    }

    /// Forwards to `Rimu.spamThread`.
    ///
    /// - Returns: One action id per message moved.
    public func spamThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try core.spamThread(mailboxId: mailboxId, threadId: threadId)
    }

    /// Forwards to `Rimu.notSpamThread`.
    ///
    /// - Returns: One action id per message moved.
    public func notSpamThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try core.notSpamThread(mailboxId: mailboxId, threadId: threadId)
    }

    /// Forwards to `Rimu.trashThread`.
    ///
    /// - Returns: The action ids.
    public func trashThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try core.trashThread(mailboxId: mailboxId, threadId: threadId)
    }

    /// Forwards to `Rimu.setThreadRead`.
    ///
    /// - Returns: The action ids.
    public func setThreadRead(mailboxId: Int64, threadId: Int64, read: Bool) throws -> [Int64] {
        try core.setThreadRead(mailboxId: mailboxId, threadId: threadId, read: read)
    }

    /// Forwards to `Rimu.undoAll`.
    ///
    /// - Returns: Whether every action was undone.
    public func undoAll(actionIds: [Int64]) throws -> Bool {
        try core.undoAll(actionIds: actionIds)
    }

    /// Forwards to `Rimu.saveDraft`.
    ///
    /// - Returns: The draft id.
    public func saveDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64 {
        try core.saveDraft(draftId: draftId, draft: draft)
    }

    /// Forwards to `Rimu.drafts`.
    ///
    /// - Returns: The saved drafts.
    public func drafts() throws -> [DraftEntry] {
        try core.drafts()
    }

    /// Forwards to `Rimu.loadDraft`.
    ///
    /// - Returns: The draft.
    public func loadDraft(draftId: Int64) throws -> DraftInfo {
        try core.loadDraft(draftId: draftId)
    }

    /// Forwards to `Rimu.setDraftForwardOf`.
    ///
    /// - Parameters:
    ///   - draftId: The saved draft.
    ///   - messageId: The forwarded message, or `nil` to clear the link.
    public func setDraftForwardOf(draftId: Int64, messageId: UInt64?) throws {
        try core.setDraftForwardOf(draftId: draftId, messageId: messageId)
    }

    /// Forwards to `Rimu.draftIsCancelledMessage`.
    ///
    /// - Parameter draftId: The saved draft.
    /// - Returns: Whether it is still a message taken back out of the Outbox.
    public func draftIsCancelledMessage(draftId: Int64) throws -> Bool {
        try core.draftIsCancelledMessage(draftId: draftId)
    }

    /// Forwards to `Rimu.deleteDraft`.
    ///
    /// - Returns: Whether it existed.
    public func deleteDraft(draftId: Int64) throws -> Bool {
        try core.deleteDraft(draftId: draftId)
    }

    /// Forwards to the bridge's `guessServers(email:)`.
    ///
    /// - Returns: The guessed servers.
    public func guessServers(email: String) -> ServerInfo {
        RimuCore.guessServers(email: email)
    }

    /// Forwards to the bridge's `googleServers()`.
    ///
    /// - Returns: Gmail's servers.
    public func googleServers() -> ServerInfo {
        RimuCore.googleServers()
    }

    /// Forwards to `Rimu.mailHostedByGoogle(email:)`.
    ///
    /// - Returns: Whether the domain's mail is Google's.
    public func mailHostedByGoogle(email: String) -> Bool {
        usesNetwork && core.mailHostedByGoogle(email: email)
    }

    /// Forwards to the bridge's `microsoftServers()`.
    ///
    /// - Returns: Outlook's servers.
    public func microsoftServers() -> ServerInfo {
        RimuCore.microsoftServers()
    }

    /// Forwards to `Rimu.findServers(email:)`.
    ///
    /// - Parameter email: The address.
    /// - Returns: The servers found, or the guess.
    public func findServers(email: String) async -> FoundServers {
        guard usesNetwork else {
            return FoundServers(servers: guessServers(email: email), username: "", source: .guess, outsideDomain: false)
        }
        return await core.findServers(email: email)
    }

    /// Forwards to `Rimu.checkLogin(servers:username:secret:auth:)`.
    public func checkLogin(servers: ServerInfo, username: String, secret: String, auth: AuthMethod) throws {
        try checkNetworkIsAllowed()
        try core.checkLogin(servers: servers, username: username, secret: secret, auth: auth)
    }

    /// Forwards to `Rimu.addAccount(email:username:displayName:servers:auth:)`.
    ///
    /// - Returns: The account id.
    public func addAccount(
        email: String, username: String, displayName: String, servers: ServerInfo, auth: AuthMethod
    ) throws -> Int64 {
        try core.addAccount(email: email, username: username, displayName: displayName, servers: servers, auth: auth)
    }

    /// Forwards to `Rimu.setObserver(observer:)`.
    public func setObserver(observer: CoreObserver?) {
        core.setObserver(observer: observer)
    }

    /// Forwards to `Rimu.startPush(accountId:secret:)`.
    public func startPush(accountId: Int64, secret: String) throws {
        try checkNetworkIsAllowed()
        try core.startPush(accountId: accountId, secret: secret)
    }

    /// Forwards to `Rimu.googleSignInAvailable()`.
    ///
    /// - Returns: Whether a Google OAuth client is configured.
    public func googleSignInAvailable() -> Bool {
        core.googleSignInAvailable()
    }

    /// Forwards to `Rimu.signInWithGoogle(loginHint:opener:)`.
    ///
    /// - Returns: The refresh token.
    public func signInWithGoogle(loginHint: String, opener: UrlOpener) throws -> String {
        try checkNetworkIsAllowed()
        return try core.signInWithGoogle(loginHint: loginHint, opener: opener)
    }

    /// Forwards to `Rimu.microsoftSignInAvailable()`.
    ///
    /// - Returns: Whether a Microsoft client id is configured.
    public func microsoftSignInAvailable() -> Bool {
        core.microsoftSignInAvailable()
    }

    /// Forwards to `Rimu.signInWithMicrosoft(loginHint:opener:)`.
    ///
    /// - Parameters:
    ///   - loginHint: The address to pre-fill.
    ///   - opener: Opens the sign-in URL.
    /// - Returns: The refresh token.
    public func signInWithMicrosoft(loginHint: String, opener: UrlOpener) throws -> String {
        try checkNetworkIsAllowed()
        return try core.signInWithMicrosoft(loginHint: loginHint, opener: opener)
    }

    /// Forwards to `Rimu.rotatedSecret(secret:)`.
    ///
    /// - Parameter secret: The secret the app holds.
    /// - Returns: The refresh token that replaced it, if any.
    public func rotatedSecret(secret: String) -> String? {
        core.rotatedSecret(secret: secret)
    }

    /// Forwards to `Rimu.stopPush(accountId:)`.
    public func stopPush(accountId: Int64) {
        core.stopPush(accountId: accountId)
    }

    /// Forwards to `Rimu.refreshPush(accountId:)`.
    public func refreshPush(accountId: Int64) -> Bool {
        usesNetwork && core.refreshPush(accountId: accountId)
    }

    /// Forwards to `Rimu.mailboxesConversations(mailboxIds:offset:limit:)`.
    ///
    /// - Parameters:
    ///   - mailboxIds: The mailboxes.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows.
    public func mailboxesConversations(mailboxIds: [Int64], offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        try core.mailboxesConversations(mailboxIds: mailboxIds, offset: offset, limit: limit)
    }

    /// Forwards to `Rimu.addSenderAddress(accountId:email:displayName:)`.
    ///
    /// - Returns: `false` for the account's own address.
    public func addSenderAddress(accountId: Int64, email: String, displayName: String) throws -> Bool {
        try core.addSenderAddress(accountId: accountId, email: email, displayName: displayName)
    }

    /// Forwards to `Rimu.removeSenderAddress(accountId:email:)`.
    ///
    /// - Returns: The alias as it was stored; `nil` when there was none.
    public func removeSenderAddress(accountId: Int64, email: String) throws -> SenderAddressInfo? {
        try core.removeSenderAddress(accountId: accountId, email: email)
    }

    /// Forwards to `Rimu.restoreSenderAddress(accountId:removed:)`.
    public func restoreSenderAddress(accountId: Int64, removed: SenderAddressInfo) throws {
        try core.restoreSenderAddress(accountId: accountId, removed: removed)
    }

    /// Forwards to `Rimu.setDefaultSender(accountId:email:)`.
    public func setDefaultSender(accountId: Int64, email: String) throws {
        try core.setDefaultSender(accountId: accountId, email: email)
    }

    /// Forwards to `Rimu.moveThreadTo(mailboxId:threadId:destinationId:)`.
    ///
    /// - Returns: The action ids.
    public func moveThreadTo(mailboxId: Int64, threadId: Int64, destinationId: Int64) throws -> [Int64] {
        try core.moveThreadTo(mailboxId: mailboxId, threadId: threadId, destinationId: destinationId)
    }

    /// Forwards to `Rimu.threadLabels(threadId:)`.
    ///
    /// - Parameter threadId: The conversation.
    /// - Returns: The labels' mailbox ids.
    public func threadLabels(threadId: Int64) throws -> [Int64] {
        try core.threadLabels(threadId: threadId)
    }

    /// Forwards to `Rimu.addThreadLabel(mailboxId:threadId:labelId:)`.
    ///
    /// - Returns: The action ids.
    public func addThreadLabel(mailboxId: Int64, threadId: Int64, labelId: Int64) throws -> [Int64] {
        try core.addThreadLabel(mailboxId: mailboxId, threadId: threadId, labelId: labelId)
    }

    /// Forwards to `Rimu.removeThreadLabel(threadId:labelId:)`.
    ///
    /// - Returns: The action ids.
    public func removeThreadLabel(threadId: Int64, labelId: Int64) throws -> [Int64] {
        try core.removeThreadLabel(threadId: threadId, labelId: labelId)
    }

    /// Forwards to `Rimu.createMailbox(accountId:secret:name:)`.
    ///
    /// - Returns: The new mailbox's id.
    public func createMailbox(accountId: Int64, secret: String, name: String) throws -> Int64 {
        try checkNetworkIsAllowed()
        return try core.createMailbox(accountId: accountId, secret: secret, name: name)
    }

    /// Forwards to `Rimu.waitingOutbox()`.
    ///
    /// - Returns: The entries.
    public func waitingOutbox() throws -> [OutboxEntry] {
        try core.waitingOutbox()
    }

    /// Forwards to `Rimu.outgoingMessage(outboxId:)`.
    ///
    /// - Returns: The message, or `nil`.
    public func outgoingMessage(outboxId: Int64) throws -> OutgoingMessage? {
        try core.outgoingMessage(outboxId: outboxId)
    }

    /// Forwards to `Rimu.outgoingInlineImage(outboxId:contentId:)`.
    ///
    /// - Returns: The image, if any.
    public func outgoingInlineImage(outboxId: Int64, contentId: String) throws -> InlineImage? {
        try core.outgoingInlineImage(outboxId: outboxId, contentId: contentId)
    }

    /// Forwards to `Rimu.outgoingAttachment(outboxId:index:)`.
    ///
    /// - Returns: The file, if any.
    public func outgoingAttachment(outboxId: Int64, index: UInt32) throws -> AttachmentFile? {
        try core.outgoingAttachment(outboxId: outboxId, index: index)
    }

    /// Forwards to `Rimu.retrySend(outboxId:)`.
    ///
    /// - Returns: Whether it was waiting.
    public func retrySend(outboxId: Int64) throws -> Bool {
        try core.retrySend(outboxId: outboxId)
    }

    /// Forwards to `Rimu.threadOutgoing(threadId:)`.
    ///
    /// - Parameter threadId: The thread.
    /// - Returns: Its waiting replies and forwards, oldest first.
    public func threadOutgoing(threadId: Int64) throws -> [OutboxEntry] {
        try core.threadOutgoing(threadId: threadId)
    }

    /// Forwards to `Rimu.outgoingThread(outboxId:)`.
    ///
    /// - Parameter outboxId: The message.
    /// - Returns: Its thread, if any.
    public func outgoingThread(outboxId: Int64) throws -> Int64? {
        try core.outgoingThread(outboxId: outboxId)
    }

    /// Forwards to `Rimu.outgoingToDraft(outboxId:)`.
    ///
    /// - Returns: The saved draft, or `nil`.
    public func outgoingToDraft(outboxId: Int64) throws -> TakenBack? {
        try core.outgoingToDraft(outboxId: outboxId)
    }

    /// Forwards to `Rimu.deliver(accountId:secret:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its secret.
    /// - Returns: What was sent and applied.
    public func deliver(accountId: Int64, secret: String) throws -> DeliverySummary {
        try checkNetworkIsAllowed()
        return try core.deliver(accountId: accountId, secret: secret)
    }

    /// Forwards to `Rimu.draftForMessage(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The saved draft id, or `nil` when it is not a draft.
    public func draftForMessage(messageId: UInt64) throws -> Int64? {
        try core.draftForMessage(messageId: messageId)
    }

    /// Forwards to `Rimu.accountServers(accountId:)`.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The servers, or `nil` without an IMAP server.
    public func accountServers(accountId: Int64) throws -> ServerInfo? {
        try core.accountServers(accountId: accountId)
    }

    /// Forwards to `Rimu.storageStats()`.
    ///
    /// - Returns: The statistics.
    public func storageStats() throws -> StorageStats {
        try core.storageStats()
    }

    /// Forwards to `Rimu.messageCounts()`.
    ///
    /// - Returns: The counts.
    public func messageCounts() throws -> MessageCounts {
        try core.messageCounts()
    }

    /// Forwards to `Rimu.latestMessageId()`.
    ///
    /// - Returns: The highest stored message id.
    public func latestMessageId() throws -> UInt64 {
        try core.latestMessageId()
    }

    /// Forwards to `Rimu.inboxMessagesAfter(accountId:afterMessageId:limit:)`.
    ///
    /// - Returns: The inbox rows stored after the mark.
    public func inboxMessagesAfter(accountId: Int64, afterMessageId: UInt64, limit: UInt32) throws -> [MessageRow] {
        try core.inboxMessagesAfter(accountId: accountId, afterMessageId: afterMessageId, limit: limit)
    }

    /// Forwards to `Rimu.messageRow(messageId:)`.
    ///
    /// - Returns: The row, or `nil` when the message is gone.
    public func messageRow(messageId: UInt64) throws -> MessageRow? {
        try core.messageRow(messageId: messageId)
    }

    /// Forwards to `Rimu.systemSearchToken()`.
    ///
    /// - Returns: The token, if any.
    public func systemSearchToken() throws -> String? {
        try core.systemSearchToken()
    }

    /// Forwards to `Rimu.resetSystemSearch(token:)`.
    ///
    /// - Parameter token: The new token, or `nil` when the feed is off.
    public func resetSystemSearch(token: String?) throws {
        try core.resetSystemSearch(token: token)
    }

    /// Forwards to `Rimu.systemSearchBatch(limit:)`.
    ///
    /// - Returns: The next messages to index.
    public func systemSearchBatch(limit: UInt32) throws -> [SystemSearchMessage] {
        try core.systemSearchBatch(limit: limit)
    }

    /// Forwards to `Rimu.markSystemSearchListed(messageIds:)`.
    ///
    /// - Parameter messageIds: The indexed messages.
    public func markSystemSearchListed(messageIds: [UInt64]) throws {
        try core.markSystemSearchListed(messageIds: messageIds)
    }

    /// Forwards to `Rimu.systemSearchRemoved(limit:)`.
    ///
    /// - Returns: The next ids to drop.
    public func systemSearchRemoved(limit: UInt32) throws -> [UInt64] {
        try core.systemSearchRemoved(limit: limit)
    }

    /// Forwards to `Rimu.forgetSystemSearchRemoved(messageIds:)`.
    ///
    /// - Parameter messageIds: The dropped messages.
    public func forgetSystemSearchRemoved(messageIds: [UInt64]) throws {
        try core.forgetSystemSearchRemoved(messageIds: messageIds)
    }
}

/// Hands the core's download progress to a closure.
private final class SearchModelProgressListener: SearchModelListener {
    /// Called with the bytes on disk and the model's size.
    private let progress: @Sendable (UInt64, UInt64) -> Void

    /// Create a listener.
    ///
    /// - Parameter progress: The closure to call.
    init(progress: @escaping @Sendable (UInt64, UInt64) -> Void) {
        self.progress = progress
    }

    /// See `SearchModelListener.onProgress(doneBytes:totalBytes:)`.
    ///
    /// - Parameters:
    ///   - doneBytes: Bytes on disk.
    ///   - totalBytes: The model's size.
    func onProgress(doneBytes: UInt64, totalBytes: UInt64) {
        progress(doneBytes, totalBytes)
    }
}
