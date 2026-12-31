import Foundation
import RimuCore

/// Everything the UI asks of the mail core.
///
/// The real implementation (`RimuMailService`) forwards to the Rust bridge;
/// tests use a fake. Every method may block (disk, index, network), so callers
/// must run them off the main thread, normally through `Background.run`.
/// The records (`MessageRow`, `MailboxInfo` and so on) are the bridge's own
/// plain value types.
public protocol MailService: AnyObject, Sendable, RulesService, SavedSearchService, TranslationService,
    AttachmentMentionService, MessageSourceService, TemplatesService, ListFilterService, EncryptionService,
    OutgoingSigningService, OutgoingEncryptionService, PastedHTMLService, BackupService, BatchService, CopiedMarkdownService
{
    /// All accounts, in creation order.
    ///
    /// - Returns: The accounts.
    /// - Throws: `RimuError` when the store fails.
    func accounts() throws -> [AccountInfo]

    /// The mailboxes of one account with their counts, in the core's order.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The mailboxes; the UI orders them with `MailboxOrdering`.
    /// - Throws: `RimuError` when the store fails.
    func mailboxes(accountId: Int64) throws -> [MailboxInfo]

    /// One window of a mailbox, newest first.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window; fewer than `limit` at the end.
    /// - Throws: `RimuError` when the store fails.
    func messages(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// One window of search results, best first.
    ///
    /// - Parameters:
    ///   - query: Text in Rimu's query language (relative dates such as
    ///     `after:today` or `before:7d` resolve in the given time zone).
    ///   - sort: Relevance, or by date either way.
    ///   - utcOffsetSeconds: The user's offset from UTC (east positive).
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The total hit count and the rows of the window.
    /// - Throws: `RimuError.Invalid` for a malformed query, others on failure.
    func searchSorted(query: String, sort: SearchSort, utcOffsetSeconds: Int32, offset: UInt32, limit: UInt32) throws -> SearchResults

    /// Which of some messages a search finds now, without reading its results.
    ///
    /// - Parameters:
    ///   - query: As for `searchSorted`.
    ///   - sort: The order of the search, which decides whether matches by meaning are in it.
    ///   - utcOffsetSeconds: The user's offset from UTC (east positive).
    ///   - messageIds: The messages.
    ///   - assumed: Flags some of them are taken to have instead of their own.
    /// - Returns: The rows of those found, as they are, in the order given, without `snippet` and `meaningOnly`.
    /// - Throws: `RimuError.Invalid` for a malformed query, others on failure.
    func searchAmong(
        query: String, sort: SearchSort, utcOffsetSeconds: Int32, messageIds: [UInt64], assumed: [AssumedFlags]
    ) throws -> [MessageRow]

    /// Render a message body as a sanitized HTML document.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads for this rendering ("load once").
    /// - Returns: The document, its remote content and tracker counts, the
    ///   loading state (always-for-sender wins over `allowRemote`) and the sender.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody

    /// Render a message body with the words a search matched marked in it.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads for this rendering ("load once").
    ///   - terms: The words to mark (`SearchHighlight.body`); empty marks nothing.
    /// - Returns: As `renderMessage`, each matched word inside `<mark class="rimu-match">`.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func renderMessageHighlighted(messageId: UInt64, allowRemote: Bool, terms: [String]) throws -> RenderedBody

    /// Render a message body in a layout, with the words a search matched marked in it.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads for this rendering ("load once").
    ///   - terms: The words to mark (`SearchHighlight.body`); empty marks nothing.
    ///   - layout: `.asSent`, or `.simplified` for HTML mail without the
    ///     sender's layout and styles, in the user's font and colours.
    /// - Returns: As `renderMessageHighlighted`; `simplified` says which
    ///   document it is and `isHtml` whether the mail can be simplified at all.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func renderMessageLaidOut(messageId: UInt64, allowRemote: Bool, terms: [String], layout: MessageLayout) throws -> RenderedBody

    /// Always load, or stop always loading, remote content from a sender.
    ///
    /// - Parameters:
    ///   - address: The sender's address, as `RenderedBody.sender` gives it.
    ///   - always: Whether its remote content always loads.
    /// - Throws: `RimuError` when the rule cannot be stored.
    func setRemoteSender(address: String, always: Bool) throws

    /// Fetch an inline image referenced by a `rimu-cid:` URL.
    ///
    /// - Parameters:
    ///   - messageId: The message the image belongs to.
    ///   - contentId: The decoded content id.
    /// - Returns: The image, or `nil` when the message has no such part.
    /// - Throws: `RimuError` when the message cannot be read.
    func inlineImage(messageId: UInt64, contentId: String) throws -> InlineImage?

    /// Mark a message read or unread.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    ///   - read: The wanted state.
    /// - Returns: The undoable action id, or `nil` when nothing changed.
    /// - Throws: `RimuError` on failure.
    func setRead(mailboxId: Int64, messageId: UInt64, read: Bool) throws -> Int64?

    /// Star or unstar a message.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    ///   - starred: The wanted state.
    /// - Returns: The undoable action id, or `nil` when nothing changed.
    /// - Throws: `RimuError` on failure.
    func setStarred(mailboxId: Int64, messageId: UInt64, starred: Bool) throws -> Int64?

    /// Archive a message.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    /// - Returns: The undoable action id.
    /// - Throws: `RimuError` on failure, for example when there is no archive.
    func archive(mailboxId: Int64, messageId: UInt64) throws -> Int64

    /// Move a message to Trash.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    /// - Returns: The undoable action id.
    /// - Throws: `RimuError` on failure.
    func trash(mailboxId: Int64, messageId: UInt64) throws -> Int64

    /// The blocked senders: new mail from them goes to Spam when Rimu receives it.
    ///
    /// - Returns: Their lower-cased addresses.
    /// - Throws: `RimuError` on failure.
    func blockedSenders() throws -> [String]

    /// Block or unblock a sender, for every account.
    ///
    /// - Parameters:
    ///   - address: The sender's address (case does not matter).
    ///   - blocked: Whether its new mail goes to Spam from now on.
    /// - Throws: `RimuError` on failure; nothing changed then.
    func setSenderBlocked(address: String, blocked: Bool) throws

    /// Hide a conversation from the Inbox until a time (local to this Mac).
    ///
    /// - Parameters:
    ///   - threadId: The conversation.
    ///   - until: When it returns (Unix seconds).
    /// - Throws: `RimuError` when the conversation is in no Inbox, or on failure.
    func snoozeThread(threadId: Int64, until: Int64) throws

    /// Bring a snoozed conversation back at once, without the "Returned" mark.
    ///
    /// - Parameter threadId: The conversation.
    /// - Returns: The time it was snoozed until, or `nil` when it was not snoozed.
    /// - Throws: `RimuError` on failure.
    func unsnoozeThread(threadId: Int64) throws -> Int64?

    /// Bring back every snoozed conversation whose time has come.
    ///
    /// - Returns: One row per returned conversation.
    /// - Throws: `RimuError` on failure.
    func returnDueSnoozes() throws -> [MessageRow]

    /// When the next snoozed conversation returns.
    ///
    /// - Returns: The earliest time (Unix seconds), or `nil` when nothing is snoozed.
    /// - Throws: `RimuError` on failure.
    func nextSnoozeDue() throws -> Int64?

    /// Take the "Returned" mark off a conversation (it was opened).
    ///
    /// - Parameter threadId: The conversation.
    /// - Throws: `RimuError` on failure.
    func clearReturned(threadId: Int64) throws

    /// Queue a message to be sent at a chosen time ("Send Later").
    ///
    /// - Parameters:
    ///   - draft: The message.
    ///   - savedDraftId: The saved draft it replaces, if any.
    ///   - sendAt: When to send it (Unix seconds).
    /// - Returns: The outbox id.
    /// - Throws: `RimuError` on failure.
    func sendScheduled(draft: DraftInfo, savedDraftId: Int64?, sendAt: Int64) throws -> Int64

    /// Make a scheduled message due now ("Send Now").
    ///
    /// - Parameter outboxId: The outbox entry.
    /// - Returns: Whether it was still waiting.
    /// - Throws: `RimuError` on failure.
    func sendNow(outboxId: Int64) throws -> Bool

    /// When the next waiting message is due.
    ///
    /// - Returns: The earliest future time (Unix seconds), or `nil` when none waits for a time.
    /// - Throws: `RimuError` on failure.
    func nextOutgoingDue() throws -> Int64?

    /// What a message offers for leaving its mailing list.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The offer, or `nil` when the message has no usable
    ///   List-Unsubscribe header, it has more than one sender or its sender
    ///   is the user, or it is in Spam, Sent or Drafts. The offer's
    ///   `senderVerified` says whether the mail provider confirmed the sender.
    /// - Throws: `RimuError` on failure.
    func unsubscribeOffer(messageId: UInt64) throws -> UnsubscribeOffer?

    /// Ask the list's server to unsubscribe (RFC 8058 one-click) and, when
    /// it accepts, remember the sender as requested.
    ///
    /// - Parameter messageId: The message whose stored header names the server.
    /// - Throws: `RimuError` when the request fails or is refused; nothing is remembered then.
    func unsubscribeOneClick(messageId: UInt64) throws

    /// Queue the list's unsubscribe email through the outbox and remember the sender as requested.
    ///
    /// - Parameters:
    ///   - messageId: The message whose stored header names the address.
    ///   - undoSeconds: The undo-send delay; 0 sends at the next delivery.
    /// - Returns: The outbox id, for `cancelSend`.
    /// - Throws: `RimuError` on failure; nothing is queued or remembered then.
    func unsubscribeEmail(messageId: UInt64, undoSeconds: UInt32) throws -> Int64

    /// Remember, or forget, that an unsubscribe request went to a sender.
    ///
    /// - Parameters:
    ///   - address: The sender's address (case does not matter).
    ///   - requested: Whether a request is out.
    /// - Throws: `RimuError` on failure.
    func setUnsubscribeRequested(address: String, requested: Bool) throws

    /// The senders an unsubscribe request was sent to.
    ///
    /// - Returns: Their lower-cased addresses.
    /// - Throws: `RimuError` on failure.
    func unsubscribeRequestedSenders() throws -> [String]

    /// The invitation card of a message that carries a calendar invitation.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The card, or `nil` when the message has no invitation the card shows.
    /// - Throws: `RimuError` on failure.
    func inviteCard(messageID: UInt64) throws -> InviteCard?

    /// Answer a message's invitation: queue the reply to the organizer
    /// through the Outbox and store the answer.
    ///
    /// - Parameters:
    ///   - messageID: The message whose stored invitation is answered.
    ///   - answer: The answer.
    ///   - undoSeconds: The undo-send delay; 0 sends at the next delivery.
    /// - Returns: The queued reply (for `undoInviteAnswer`), the organizer's name and the answer it replaced.
    /// - Throws: `RimuError` on failure; nothing is queued or stored then.
    func answerInvite(messageID: UInt64, answer: InviteAnswer, undoSeconds: UInt32) throws -> InviteReply

    /// Take an answer back: cancel its queued reply and put back the answer
    /// stored before, both or neither.
    ///
    /// - Parameters:
    ///   - messageID: The message whose invitation was answered.
    ///   - outboxID: The queued reply.
    ///   - previous: The answer `answerInvite` replaced (`nil`: none).
    /// - Returns: `false`, with nothing changed, when the reply is on its way or sent.
    /// - Throws: `RimuError` on failure; nothing is changed then.
    func undoInviteAnswer(messageID: UInt64, outboxID: Int64, previous: StoredInviteAnswer?) throws -> Bool

    /// The message's invitation as an iCalendar file, for the Mac's calendar app.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The file's bytes, or `nil` when the message has no invitation.
    /// - Throws: `RimuError` on failure.
    func inviteICS(messageID: UInt64) throws -> Data?

    /// Move a message to its account's Spam folder ("Move to Spam").
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    /// - Returns: The undoable action id.
    /// - Throws: `RimuError` on failure, for example when the account has no Spam folder.
    func spam(mailboxId: Int64, messageId: UInt64) throws -> Int64

    /// Move a message from the Spam folder to its account's Inbox ("Not Spam").
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox the message is viewed in.
    ///   - messageId: The message.
    /// - Returns: The undoable action id.
    /// - Throws: `RimuError` on failure.
    func notSpam(mailboxId: Int64, messageId: UInt64) throws -> Int64

    /// Move a conversation as seen in a mailbox to its account's Spam folder.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    /// - Returns: One action id per message moved.
    /// - Throws: `RimuError` on failure, for example when the account has no Spam folder.
    func spamThread(mailboxId: Int64, threadId: Int64) throws -> [Int64]

    /// Move a conversation as seen in a mailbox (the Spam folder) to its account's Inbox.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    /// - Returns: One action id per message moved.
    /// - Throws: `RimuError` on failure.
    func notSpamThread(mailboxId: Int64, threadId: Int64) throws -> [Int64]

    /// Undo an action that has not reached the server yet.
    ///
    /// - Parameter actionId: An id returned by one of the action methods.
    /// - Returns: `true` when undone, `false` when it was already sent.
    /// - Throws: `RimuError` on failure.
    func undo(actionId: Int64) throws -> Bool

    /// Run one blocking sync round for an account.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: What the Keychain holds for it (password, or Google refresh token); never stored by the core.
    /// - Returns: What the round did.
    /// - Throws: `RimuError.Login` (also for a revoked Google token), `RimuError.Network` and others.
    func sync(accountId: Int64, secret: String) throws -> SyncSummary

    /// Header details of a message: people, attachments, the mailbox to act on.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The details.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func messageDetails(messageId: UInt64) throws -> MessageDetailsInfo

    /// Prepare a reply draft: recipients, `Re:` subject and the original,
    /// kept whole apart from the text (`DraftInfo.quoted`) and sent as a quote.
    ///
    /// - Parameters:
    ///   - messageId: The message replied to.
    ///   - replyAll: Whether to include the other recipients.
    /// - Returns: The draft, its body two blank lines to type in.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func replyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo

    /// Render Markdown as a complete, CSP-wrapped HTML document for the live preview.
    ///
    /// - Parameter markdown: The draft body.
    /// - Returns: The document.
    func previewMarkdown(markdown: String) -> String

    /// Queue a message for sending; the next sync after the undo window sends it.
    ///
    /// - Parameters:
    ///   - draft: The message.
    ///   - savedDraftId: Its saved draft, deleted once queued; `nil` if never saved.
    ///   - undoSeconds: How long it waits in the outbox before it may be sent (0: at once).
    /// - Returns: The outbox id for `outgoingToDraft(outboxId:)`.
    /// - Throws: `RimuError.Invalid` for a draft the core refuses, others on failure.
    func send(draft: DraftInfo, savedDraftId: Int64?, undoSeconds: UInt32) throws -> Int64

    /// Take a message back out of the outbox and keep nothing of it. What the
    /// user wrote is taken back with `outgoingToDraft(outboxId:)`.
    ///
    /// - Parameter outboxId: The id `send(draft:)` returned.
    /// - Returns: `true` when cancelled, `false` when it was already sent.
    /// - Throws: `RimuError` on failure.
    func cancelSend(outboxId: Int64) throws -> Bool

    /// The outbox of an account, oldest first.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The entries.
    /// - Throws: `RimuError` when the store fails.
    func outbox(accountId: Int64) throws -> [OutboxEntry]

    /// Queued and failed messages of all accounts, newest first (the Outbox).
    ///
    /// - Returns: The entries.
    /// - Throws: `RimuError` when the store fails.
    func waitingOutbox() throws -> [OutboxEntry]

    /// A waiting message as it will be sent: its sanitised document,
    /// recipients and attachments.
    ///
    /// - Parameter outboxId: The message.
    /// - Returns: The message, or `nil` when it is gone.
    /// - Throws: `RimuError` when the store fails.
    func outgoingMessage(outboxId: Int64) throws -> OutgoingMessage?

    /// An inline image of a waiting message.
    ///
    /// - Parameters:
    ///   - outboxId: The message.
    ///   - contentId: The image's content id.
    /// - Returns: The image, if any.
    /// - Throws: `RimuError` when the store fails.
    func outgoingInlineImage(outboxId: Int64, contentId: String) throws -> InlineImage?

    /// An attachment of a waiting message.
    ///
    /// - Parameters:
    ///   - outboxId: The message.
    ///   - index: The attachment's position.
    /// - Returns: The file, if any.
    /// - Throws: `RimuError` when the store fails.
    func outgoingAttachment(outboxId: Int64, index: UInt32) throws -> AttachmentFile?

    /// Make a waiting message due at once (clearing a permanent failure).
    ///
    /// - Parameter outboxId: The message.
    /// - Returns: Whether it was still waiting.
    /// - Throws: `RimuError` when the store fails.
    func retrySend(outboxId: Int64) throws -> Bool

    /// The replies and forwards of a conversation still waiting to go out
    /// (queued or failed), oldest first, for its "Outgoing message" rows.
    /// Messages the server accepted are not listed: they are in `threadMessages`.
    ///
    /// - Parameter threadId: The thread id from a row.
    /// - Returns: The waiting entries, oldest first.
    /// - Throws: `RimuError` when the store fails.
    func threadOutgoing(threadId: Int64) throws -> [OutboxEntry]

    /// The conversation a waiting outgoing message belongs to.
    ///
    /// - Parameter outboxId: The message.
    /// - Returns: The thread id, or `nil` for mail that starts a conversation or an entry that is gone.
    /// - Throws: `RimuError` when the store fails.
    func outgoingThread(outboxId: Int64) throws -> Int64?

    /// Take a waiting message out of the queue as a saved draft with everything it had.
    ///
    /// - Parameter outboxId: The message.
    /// - Returns: The saved draft, or `nil` when it was already sent or cancelled.
    /// - Throws: `RimuError` when the store fails.
    func outgoingToDraft(outboxId: Int64) throws -> TakenBack?

    /// The unified smart mailboxes (All inboxes, Starred, Drafts, Sent, Archive,
    /// Spam, Trash) with counts across accounts, in sidebar order.
    ///
    /// - Returns: The smart mailboxes.
    /// - Throws: `RimuError` when the store fails.
    func smartMailboxes() throws -> [SmartMailboxInfo]

    /// One window of a smart mailbox, newest first; each row names its mailbox.
    ///
    /// - Parameters:
    ///   - kind: The smart mailbox.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window.
    /// - Throws: `RimuError` when the store fails.
    func smartMessages(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// Fetch one attachment of a message, to preview, open or save it.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - index: The attachment's position in `MessageDetailsInfo.attachments`.
    /// - Returns: The file, or `nil` when there is none at that position.
    /// - Throws: `RimuError` when the message cannot be read.
    func attachment(messageId: UInt64, index: UInt32) throws -> AttachmentFile?

    /// Suggest recipients for text typed in an address field, people written
    /// to often and recently first.
    ///
    /// - Parameters:
    ///   - typed: The text typed so far.
    ///   - limit: The maximum number of suggestions.
    /// - Returns: The suggestions.
    /// - Throws: `RimuError` when the store fails.
    func suggestRecipients(typed: String, limit: UInt32) throws -> [Person]

    /// What the mail on this Mac says about an address, over all accounts.
    ///
    /// - Parameter email: The address, in any letter case.
    /// - Returns: The details, or `nil` for an address no mail came from or went to.
    /// - Throws: `RimuError` when the store fails.
    func contactDetails(email: String) throws -> ContactDetails?

    /// One window of a mailbox's conversations, newest first: one row per thread.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows; `threadCount` is the thread's messages in the mailbox.
    /// - Throws: `RimuError` when the store fails.
    func mailboxConversations(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// One window of a smart mailbox's conversations, newest first.
    ///
    /// - Parameters:
    ///   - kind: The smart mailbox.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows.
    /// - Throws: `RimuError` when the store fails.
    func smartConversations(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// The messages of a conversation, oldest first, each naming its mailbox.
    ///
    /// Messages only in Trash or Junk, and drafts, are left out unless the
    /// conversation is opened from the mailbox they are in.
    ///
    /// - Parameters:
    ///   - threadId: The thread id from a row.
    ///   - openedMessage: The id of the row the conversation is opened from, if any.
    ///   - openedFrom: That row's mailbox; `nil` when it names none (the
    ///     mailboxes the opened message is in then count).
    /// - Returns: The messages.
    /// - Throws: `RimuError` when the store fails.
    func threadMessages(threadId: Int64, openedMessage: UInt64?, openedFrom: Int64?) throws -> [MessageRow]

    /// Archive a conversation as seen in a mailbox.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    /// - Returns: One action id per message moved, for `undoAll(actionIds:)`.
    /// - Throws: `RimuError` on failure.
    func archiveThread(mailboxId: Int64, threadId: Int64) throws -> [Int64]

    /// Move a whole conversation as seen in a mailbox to another mailbox of
    /// the same account.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox it is seen in.
    ///   - threadId: The conversation.
    ///   - destinationId: The mailbox to move it to.
    /// - Returns: One action id per message moved (empty when already there), for `undoAll`.
    /// - Throws: `RimuError` for mailboxes of different accounts.
    func moveThreadTo(mailboxId: Int64, threadId: Int64, destinationId: Int64) throws -> [Int64]

    /// The labels of a conversation (Gmail): the folders that hold any of
    /// its messages. A label added a moment ago counts at once.
    ///
    /// - Parameter threadId: The conversation.
    /// - Returns: The labels' mailbox ids.
    /// - Throws: `RimuError` on failure.
    func threadLabels(threadId: Int64) throws -> [Int64]

    /// Give a whole conversation another label (Gmail) without moving it.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox it is seen in.
    ///   - threadId: The conversation.
    ///   - labelId: The label's mailbox.
    /// - Returns: One action id per message labelled (empty when all had it), for `undoAll`.
    /// - Throws: `RimuError` for mailboxes of different accounts.
    func addThreadLabel(mailboxId: Int64, threadId: Int64, labelId: Int64) throws -> [Int64]

    /// Take a label off a whole conversation (Gmail); it keeps its other labels.
    ///
    /// - Parameters:
    ///   - threadId: The conversation.
    ///   - labelId: The label's mailbox.
    /// - Returns: One action id per message, for `undoAll`.
    /// - Throws: `RimuError` on failure.
    func removeThreadLabel(threadId: Int64, labelId: Int64) throws -> [Int64]

    /// Create a folder (a label on Gmail) on the account's server; blocks on
    /// the network.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - name: The name as typed ("Clients/Acme" nests it).
    /// - Returns: The new mailbox's id, usable at once.
    /// - Throws: `RimuError` when the server refuses the name or cannot be reached.
    func createMailbox(accountId: Int64, secret: String, name: String) throws -> Int64

    /// Create a folder (a label on Gmail) inside another one, or at the top
    /// level, on the account's server; blocks on the network. The core
    /// builds the full name with the server's hierarchy delimiter.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - parentId: The mailbox to create it in, or `nil` for the top level.
    ///   - name: The new folder's own name (the leaf), as typed.
    /// - Returns: The new mailbox, usable at once.
    /// - Throws: `RimuError` when the server refuses the name or cannot be reached.
    func createMailboxIn(accountId: Int64, secret: String, parentId: Int64?, name: String) throws -> MailboxInfo

    /// Rename a folder or label on the account's server, keeping its parent;
    /// its subfolders move with it and its id stays. The core also rewrites
    /// saved searches that name it (`in:Old`). Blocks on the network.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    ///   - name: Its new own name (the leaf).
    /// - Returns: The renamed mailbox.
    /// - Throws: `RimuError` when the server refuses or cannot be reached.
    func renameMailbox(accountId: Int64, secret: String, mailboxId: Int64, name: String) throws -> MailboxInfo

    /// Move a folder or label into another one or to the top level on the
    /// account's server; its subfolders move with it, its id and own name
    /// stay, and saved searches that name it follow. Blocks on the network.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    ///   - parent: Where it goes.
    /// - Returns: The moved mailbox (as it was when it is there already).
    /// - Throws: `RimuError` when the place is refused, or the server refuses or cannot be reached.
    func moveMailbox(accountId: Int64, secret: String, mailboxId: Int64, parent: MoveParent) throws -> MailboxInfo

    /// Delete a folder or label and every folder under it on the account's
    /// server, and locally. Blocks on the network. When there is more by now
    /// than was approved, here or on the server (a folder, a rule, or mail
    /// where there was none), nothing is deleted.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    ///   - approved: What the user approved to lose with it.
    /// - Returns: What came of it.
    /// - Throws: `RimuError` when the server refuses or cannot be reached.
    func deleteMailbox(accountId: Int64, secret: String, mailboxId: Int64, approved: FolderDeleteSummary) throws -> FolderDeletion

    /// What deleting a folder would take with it, read from the local store.
    ///
    /// - Parameter mailboxId: The folder.
    /// - Returns: Its conversations, the names of the folders under it and the rules that file mail into it.
    /// - Throws: `RimuError` when the store fails or the folder is unknown.
    func mailboxDeleteSummary(mailboxId: Int64) throws -> FolderDeleteSummary

    /// Move a conversation as seen in a mailbox to Trash.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    /// - Returns: One action id per message moved.
    /// - Throws: `RimuError` on failure.
    func trashThread(mailboxId: Int64, threadId: Int64) throws -> [Int64]

    /// Mark a conversation as seen in a mailbox read or unread.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    ///   - read: The wanted state.
    /// - Returns: The ids of the actions that changed something.
    /// - Throws: `RimuError` on failure.
    func setThreadRead(mailboxId: Int64, threadId: Int64, read: Bool) throws -> [Int64]

    /// Undo several actions, newest first.
    ///
    /// - Parameter actionIds: The actions.
    /// - Returns: `true` only if every one could still be undone.
    /// - Throws: `RimuError` on failure.
    func undoAll(actionIds: [Int64]) throws -> Bool

    /// Save a draft locally.
    ///
    /// - Parameters:
    ///   - draftId: The id from an earlier save of the same draft, or `nil`.
    ///   - draft: The draft.
    /// - Returns: The draft id.
    /// - Throws: `RimuError` on failure.
    func saveDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64

    /// Saved drafts, most recently edited first.
    ///
    /// - Returns: The entries.
    /// - Throws: `RimuError` on failure.
    func drafts() throws -> [DraftEntry]

    /// Load a saved draft.
    ///
    /// - Parameter draftId: The draft.
    /// - Returns: The draft with its files.
    /// - Throws: `RimuError.NotFound` when it is gone.
    func loadDraft(draftId: Int64) throws -> DraftInfo

    /// Link a saved forward draft to the message it was started from, so
    /// `drafts()` reports it with `forwardOf` and `forwardThreadId`; the link
    /// survives later saves. `nil` clears it.
    ///
    /// - Parameters:
    ///   - draftId: The saved draft.
    ///   - messageId: The forwarded message, or `nil`.
    /// - Throws: `RimuError` when the draft does not exist.
    func setDraftForwardOf(draftId: Int64, messageId: UInt64?) throws

    /// Whether a saved draft is still the message that was taken back
    /// out of the Outbox (Cancel), not changed since. Such a draft is
    /// the user's message even with nothing typed in it.
    ///
    /// - Parameter draftId: The saved draft.
    /// - Returns: `false` for any other draft and for one that is gone.
    /// - Throws: `RimuError` when the store cannot be read.
    func draftIsCancelledMessage(draftId: Int64) throws -> Bool

    /// Delete a saved draft.
    ///
    /// - Parameter draftId: The draft.
    /// - Returns: Whether it existed.
    /// - Throws: `RimuError` on failure.
    func deleteDraft(draftId: Int64) throws -> Bool

    /// Guess the servers for an address (known providers, else `imap.`/`smtp.` + domain).
    ///
    /// - Parameter email: The address.
    /// - Returns: The guessed servers.
    func guessServers(email: String) -> ServerInfo

    /// Gmail's servers, for every account that signs in with Google
    /// (gmail.com and Google Workspace domains alike).
    ///
    /// - Returns: The servers.
    func googleServers() -> ServerInfo

    /// Whether an address's domain gets its mail through Google (its MX
    /// records point at Google), so the account needs Gmail's servers and an
    /// app password. gmail.com and googlemail.com need no lookup; a failed
    /// or slow lookup counts as "no". Blocks (up to three seconds).
    ///
    /// - Parameter email: The address.
    /// - Returns: `true` when the mail is Google's.
    func mailHostedByGoogle(email: String) -> Bool

    /// Outlook's servers, for an account that signs in with Microsoft
    /// (Outlook.com and Microsoft 365 domains alike).
    ///
    /// - Returns: The servers.
    func microsoftServers() -> ServerInfo

    /// Look up the servers of an address, to fill in the account form: the
    /// known providers at once, else what its domain or a provider database
    /// says, else the guess. Takes up to five seconds and does not block;
    /// only the domain leaves this Mac. The user must see the servers before
    /// a password is sent to them.
    ///
    /// - Parameter email: The address, once the user stopped typing it.
    /// - Returns: The servers, the user name when it is not the address, and
    ///   where they were found.
    func findServers(email: String) async -> FoundServers

    /// Check that servers accept a user name and secret; stores nothing.
    ///
    /// - Parameters:
    ///   - servers: The servers.
    ///   - username: The name to sign in with (usually the address).
    ///   - secret: The password, or for Google and Microsoft the refresh token.
    ///   - auth: How the account signs in.
    /// - Throws: `RimuError.Login` for refused credentials, `.Network` when unreachable.
    func checkLogin(servers: ServerInfo, username: String, secret: String, auth: AuthMethod) throws

    /// Add an account, or update an existing one's name, servers and sign-in method.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - username: The name to sign in with; empty or the address when the address is the user name.
    ///   - displayName: The name.
    ///   - servers: The servers.
    ///   - auth: How it signs in (decides what the Keychain holds).
    /// - Returns: The account id.
    /// - Throws: `RimuError` on failure.
    func addAccount(email: String, username: String, displayName: String, servers: ServerInfo, auth: AuthMethod) throws -> Int64

    /// A forward draft of a message: no recipients, a "Fwd:" subject, two
    /// empty typing lines as its Markdown, the original apart from it in
    /// `quoted` (HTML with a "Forwarded message" header and its plain-text
    /// counterpart) and the original's attachments (inline images the
    /// quoted HTML references keep their content ids).
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The draft.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func forwardDraft(messageId: UInt64) throws -> DraftInfo

    /// Render a draft's quoted original for display.
    ///
    /// - Parameters:
    ///   - html: The quoted HTML fragment (`QuotedOriginal.html`).
    ///   - forwardOf: The message the original belongs to (the one
    ///     forwarded, or the one answered); remote content stays blocked
    ///     unless its sender is in the "always load" list.
    /// - Returns: A complete safe HTML document (inline images as
    ///   `rimu-cid:` sources), whether it needs the light paper card, and
    ///   whether it is the original of a forward or of a reply.
    /// - Throws: `RimuError` on failure.
    func renderQuoted(html: String, forwardOf: UInt64?) throws -> QuotedDocument

    /// The senders whose remote content always loads.
    ///
    /// - Returns: Lower-cased addresses, sorted.
    /// - Throws: `RimuError` when the store fails.
    func remoteSenders() throws -> [String]

    /// Change the name the app shows for an account. The name on sent mail is not changed.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - label: The new label (empty for none: the app then shows the display name, else the address).
    /// - Throws: `RimuError` when the account is unknown or the store fails.
    func setAccountLabel(accountId: Int64, label: String) throws

    /// Change an account's display name and signature.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - displayName: The new display name, written on sent mail (may be empty).
    ///   - signature: The new signature in Markdown (may be empty).
    /// - Throws: `RimuError` when the account is unknown or the store fails.
    func updateAccount(accountId: Int64, displayName: String, signature: String) throws

    /// Choose which mail gets an account's signature and where it goes.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - options: A switch each for new mail, replies and forwards, and the
    ///     place in a reply or forward.
    /// - Throws: `RimuError` when the account is unknown or the store fails.
    func setSignatureOptions(accountId: Int64, options: SignatureChoices) throws

    /// Remove an account from this Mac: its live connection stops and its
    /// local mail, drafts and outbox are deleted; the server is untouched.
    /// In the same step the drafts to keep, any saved after the call, and what
    /// was in the outbox and not sent become drafts without an account.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - keptDrafts: The saved drafts that stay.
    ///   - deletedDrafts: Those the user chose to delete, also ones without an account.
    /// - Returns: How many messages were deleted, which saved drafts stay, and what was in the outbox and not sent.
    /// - Throws: `RimuError` when the account is unknown or the store fails.
    func removeAccount(accountId: Int64, keptDrafts: [Int64], deletedDrafts: [Int64]) throws -> RemovedAccount

    /// The drafts without an account. Each leaves in the step that saves
    /// (`saveDraft`), queues (`send`, `sendScheduled`) or deletes
    /// (`deleteDraft`) it under its id.
    ///
    /// - Returns: The drafts, in the order they were made.
    /// - Throws: `RimuError` when the store cannot be read.
    func leftDrafts() throws -> [LeftDraft]

    /// Store what is written in a draft without an account.
    ///
    /// - Parameters:
    ///   - draftId: Its id, or `nil` for one that is stored nowhere.
    ///   - draft: The draft; its account and sender are not kept.
    /// - Returns: Its id.
    /// - Throws: `RimuError` on failure, `NotFound` when it has left.
    func keepLeftDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64

    /// Set or clear who is told about background changes (called on a background thread).
    ///
    /// - Parameter observer: The observer, or `nil`.
    func setObserver(observer: CoreObserver?)

    /// Keep an account's inbox live over IMAP IDLE; returns at once.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: What the Keychain holds for it.
    /// - Throws: `RimuError.NotFound` for an unknown account.
    func startPush(accountId: Int64, secret: String) throws

    /// Whether "Sign in with Google" can be offered (a Google OAuth client is configured).
    ///
    /// - Returns: `true` when available.
    func googleSignInAvailable() -> Bool

    /// Sign in with Google in the user's browser; blocks (up to five minutes).
    ///
    /// - Parameters:
    ///   - loginHint: The address to pre-fill on Google's page.
    ///   - opener: Opens the sign-in URL in the default browser (called on a background thread).
    /// - Returns: The refresh token, to be stored in the Keychain.
    /// - Throws: `.Invalid` when not configured, `.Login` when cancelled or refused, `.Network` on connection problems.
    func signInWithGoogle(loginHint: String, opener: UrlOpener) throws -> String

    /// Whether "Sign in with Microsoft" can be offered (a Microsoft OAuth client id is configured).
    ///
    /// - Returns: `true` when available.
    func microsoftSignInAvailable() -> Bool

    /// Sign in with Microsoft in the user's browser; blocks (up to five minutes).
    ///
    /// - Parameters:
    ///   - loginHint: The address to pre-fill on Microsoft's page.
    ///   - opener: Opens the sign-in URL in the default browser (called on a background thread).
    /// - Returns: The refresh token, to be stored in the Keychain.
    /// - Throws: `.Invalid` when not configured, `.Login` when cancelled or refused, `.Network` on connection problems.
    func signInWithMicrosoft(loginHint: String, opener: UrlOpener) throws -> String

    /// The refresh token that replaced one the app holds, if the provider
    /// replaced it while it was used (Microsoft does). Never blocks on the network.
    ///
    /// - Parameter secret: The secret the app passed to `checkLogin`, `sync`, `deliver` or `startPush`.
    /// - Returns: The newer refresh token, to be stored in the Keychain in its place; `nil` when the secret is current.
    func rotatedSecret(secret: String) -> String?

    /// Stop an account's live connection, if running.
    ///
    /// - Parameter accountId: The account.
    func stopPush(accountId: Int64)

    /// Make an account's live connection check for mail now: one waiting to
    /// reconnect tries at once, a live one syncs the inbox again. Returns at
    /// once; the outcome arrives as the usual events.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: `false` when no live connection runs for the account.
    func refreshPush(accountId: Int64) -> Bool

    /// The highest message id stored so far (0 when empty); ids follow storage
    /// order, so it marks "seen up to here" for notifications.
    ///
    /// - Returns: The id.
    /// - Throws: `RimuError` when the store fails.
    func latestMessageId() throws -> UInt64

    /// An account's inbox messages stored after a mark, most recently stored first.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - afterMessageId: The mark.
    ///   - limit: The most rows.
    /// - Returns: The rows, each naming its mailbox.
    /// - Throws: `RimuError` when the store fails.
    func inboxMessagesAfter(accountId: Int64, afterMessageId: UInt64, limit: UInt32) throws -> [MessageRow]

    /// How much mail is kept on this Mac: message counts and the size on disk
    /// of the store and the search index. Walks the data directory.
    ///
    /// - Returns: The statistics.
    /// - Throws: `RimuError` when the store fails.
    func storageStats() throws -> StorageStats

    /// How many messages are stored and how many still wait for the search
    /// index. Reads no directories, so it is cheap during a sync.
    ///
    /// - Returns: The counts.
    /// - Throws: `RimuError` when the store fails.
    func messageCounts() throws -> MessageCounts

    /// The domain a sender's logo is looked up under, or `nil` when the
    /// sender gets initials only (a personal mail provider such as Gmail, or
    /// an address without a usable domain). Pure; no network.
    ///
    /// - Parameter email: The sender's address.
    /// - Returns: The lower-cased lookup domain, or `nil`.
    func logoDomain(email: String) -> String?

    /// Whether the account's provider vouches for a message's sender; only
    /// such a sender is shown with a logo. Reads the stored message, so call
    /// it off the main thread.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: `false` for mail in Junk, a message opened from a file and
    ///   a sender nobody checked.
    /// - Throws: `RimuError` when the message is gone or the store fails.
    func isSenderVerified(messageID: UInt64) throws -> Bool

    /// The cached logo of a domain, without any network (fast).
    ///
    /// - Parameter domain: A domain from `logoDomain(email:)`.
    /// - Returns: The cached logo, if any, and whether a lookup is due.
    /// - Throws: `RimuError` when the store fails.
    func senderLogo(domain: String) throws -> SenderLogoState

    /// Look a domain's logo up on the network (BIMI, then the favicon) and
    /// cache the answer. Blocks for up to a few seconds; never call it on the
    /// main thread. Concurrent calls for one domain share one lookup.
    ///
    /// - Parameters:
    ///   - domain: A domain from `logoDomain(email:)`.
    ///   - skipBimi: Skip BIMI (its SVG could not be drawn) and take the favicon.
    /// - Returns: The logo, or `nil` when there is none or the network is down.
    /// - Throws: `RimuError` when the store fails.
    func fetchSenderLogo(domain: String, skipBimi: Bool) throws -> SenderLogo?

    /// Check the known-tracker list online and use a newer one (the core
    /// checks at most once a day and does nothing without a configured URL).
    /// Blocks for up to a few seconds; never call it on the main thread.
    ///
    /// - Returns: The outcome, for the Activity log.
    func refreshTrackerList() -> TrackerListRefresh

    /// Index a few of the newest messages for search by meaning (embed them)
    /// and save the result. Call it repeatedly from a low-priority thread,
    /// never the main thread: the model runs on the calling thread, each
    /// message takes about 50 ms of one core, and the first call with work
    /// loads the model (never downloading it: see `downloadSearchModel`). A
    /// search that starts meanwhile goes first: the step then returns early.
    ///
    /// - Parameter maxMessages: The most messages to index; zero only counts.
    /// - Returns: What was indexed and what is left (all zero when search by
    ///   meaning is off).
    /// - Throws: `RimuError` when the model cannot be loaded or the store fails.
    func embedStep(maxMessages: UInt32) throws -> EmbedProgress

    /// Read the text in the next attachments that may be scans, newest mail
    /// first, and make it searchable. Blocks for as long as the recognizer
    /// does: call it from a low-priority thread, never the main thread.
    ///
    /// - Parameters:
    ///   - recognizer: Reads the files.
    ///   - maxFiles: The most files to look at; zero only counts.
    /// - Returns: What was looked at (zero when nothing can be done now),
    ///   what is left, and whether the recognizer asked to stop.
    /// - Throws: `RimuError` when the store fails.
    func recognizeScansStep(recognizer: any TextRecognizer, maxFiles: UInt32) throws -> ScanProgress

    /// Whether the model behind search by meaning is complete on disk.
    /// Reads a few files: call it off the main thread.
    ///
    /// - Returns: `true` when search by meaning can run without a download.
    func searchModelReady() -> Bool

    /// The size of the model behind search by meaning.
    ///
    /// - Returns: The bytes a full download fetches.
    func searchModelSize() -> UInt64

    /// Download the model behind search by meaning into the data directory.
    /// Blocks until the download ends: call it off the main thread. It
    /// continues from where an earlier download stopped, and sends nothing
    /// about the user or their mail.
    ///
    /// - Parameter progress: Called on the downloading thread with the bytes
    ///   on disk and the model's size, about every 256 KB.
    /// - Returns: `.ready` when the model is complete (at once when it
    ///   already was), `.stopped` after `stopSearchModelDownload()`.
    /// - Throws: `RimuError.Network` when the download failed,
    ///   `RimuError.Storage` when the disk did, `RimuError.Invalid` when a
    ///   download is already running.
    func downloadSearchModel(progress: @escaping @Sendable (UInt64, UInt64) -> Void) throws -> SearchModelDownload

    /// Ask a running model download to stop; what it fetched is kept.
    func stopSearchModelDownload()

    /// Switch search by meaning on or off in the core. It is switched on
    /// only when the model is complete on disk. Call it off the main thread.
    ///
    /// - Parameter enabled: Whether the user wants it.
    /// - Returns: Whether search by meaning is on afterwards.
    func setSearchByMeaning(enabled: Bool) -> Bool

    /// Whether the core searches by meaning right now.
    ///
    /// - Returns: `true` while mail is indexed for meaning and searches use it.
    func searchByMeaning() -> Bool

    /// Describe the known-tracker list in use, without any network.
    ///
    /// - Returns: Its size, revision, source, update time and last failure.
    /// - Throws: `RimuError` when the store fails.
    func trackerListInfo() throws -> TrackerListInfo

    /// Put a logo into the cache directly (snapshot runs seed logos from files).
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - mime: The image type, `image/*`.
    ///   - bytes: The image, at most 512 KB.
    /// - Throws: `RimuError.Invalid` for another type or a larger image.
    func storeSenderLogo(domain: String, mime: String, bytes: Data) throws

    /// The conversations of several mailboxes together, newest first: one row
    /// per thread across them, each naming its own mailbox (a parent label).
    ///
    /// - Parameters:
    ///   - mailboxIds: The mailboxes; empty gives no rows.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The rows of the window.
    /// - Throws: `RimuError` when the store fails.
    func mailboxesConversations(mailboxIds: [Int64], offset: UInt32, limit: UInt32) throws -> [MessageRow]

    /// Send an account's due mail and apply its due actions now, on short
    /// connections, without syncing; safe while a round of the account runs.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    /// - Returns: What was sent and applied.
    /// - Throws: `RimuError.Login` / `.Network` like a sync.
    func deliver(accountId: Int64, secret: String) throws -> DeliverySummary

    /// Add an address the account can send from, or rename an existing alias.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - email: The address.
    ///   - displayName: Its display name.
    /// - Returns: `false` when it is the account's own address.
    /// - Throws: `RimuError` when the store fails.
    func addSenderAddress(accountId: Int64, email: String, displayName: String) throws -> Bool

    /// Remove an alias of an account.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - email: The alias.
    /// - Returns: The alias as it was stored; `nil` when there was none.
    /// - Throws: `RimuError` when the store fails.
    func removeSenderAddress(accountId: Int64, email: String) throws -> SenderAddressInfo?

    /// Bring a removed alias back as it was, all of it or nothing. If it was
    /// the default it is that again, unless another alias was made the default since.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - removed: What `removeSenderAddress(accountId:email:)` returned. An
    ///     address the account has again already stays as it is.
    /// - Throws: `RimuError` when the store fails.
    func restoreSenderAddress(accountId: Int64, removed: SenderAddressInfo) throws

    /// Make one of an account's addresses its default.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - email: The address.
    /// - Throws: `RimuError` when it is not one of the account's addresses.
    func setDefaultSender(accountId: Int64, email: String) throws

    /// The saved draft to open for a message in a Drafts mailbox (a draft
    /// from another mail client is turned into a saved draft first).
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The draft id for `loadDraft`, or `nil` when it is not a draft.
    /// - Throws: `RimuError` when the store fails.
    func draftForMessage(messageId: UInt64) throws -> Int64?

    /// The servers configured for an account, for display (an error naming its host).
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The servers, or `nil` when it has no IMAP server configured.
    /// - Throws: `RimuError` when the store fails.
    func accountServers(accountId: Int64) throws -> ServerInfo?

    /// One message as a list row, to open it from outside a list (a result
    /// picked in Spotlight).
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The row with the mailbox to act on, or `nil` when it is no longer stored.
    /// - Throws: `RimuError` when the store fails.
    func messageRow(messageId: UInt64) throws -> MessageRow?

    /// The token of the system search index this store feeds (Spotlight).
    ///
    /// - Returns: The token, or `nil` when the store feeds no index.
    /// - Throws: `RimuError` when the store fails.
    func systemSearchToken() throws -> String?

    /// Start the system search feed over after the index was emptied.
    ///
    /// - Parameter token: The token of the index fed from now on, or `nil` when the feed is off.
    /// - Throws: `RimuError` when the store fails.
    func resetSystemSearch(token: String?) throws

    /// The next messages to hand to the system search index, newest first
    /// (never mail only in Trash or Junk, nor drafts).
    ///
    /// - Parameter limit: The most messages to return.
    /// - Returns: The messages; empty when nothing waits.
    /// - Throws: `RimuError` when the store fails.
    func systemSearchBatch(limit: UInt32) throws -> [SystemSearchMessage]

    /// Record that the system search index took messages in.
    ///
    /// - Parameter messageIds: The ids of a batch from `systemSearchBatch`.
    /// - Throws: `RimuError` when the store fails.
    func markSystemSearchListed(messageIds: [UInt64]) throws

    /// The next messages the system search index must drop: deleted mail,
    /// mail of a removed account, mail now only in Trash, Junk or Drafts.
    ///
    /// - Parameter limit: The most ids to return.
    /// - Returns: The ids; empty when the index is up to date.
    /// - Throws: `RimuError` when the store fails.
    func systemSearchRemoved(limit: UInt32) throws -> [UInt64]

    /// Record that the system search index dropped messages.
    ///
    /// - Parameter messageIds: The ids returned by `systemSearchRemoved`.
    /// - Throws: `RimuError` when the store fails.
    func forgetSystemSearchRemoved(messageIds: [UInt64]) throws
}
