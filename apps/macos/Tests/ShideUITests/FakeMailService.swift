import Foundation
import ShideCore
import ShideUI

/// An in-memory `MailService` for view model tests.
///
/// Mailboxes hold ordered message ids; actions return ids that `undo` can
/// revert. Every call records whether it ran on the main thread, so tests can
/// check that the models keep the bridge off it. It never touches disk or network.
final class FakeMailService: MailService, @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()

    /// The accounts.
    private var accountList: [AccountInfo] = []
    /// Mailboxes by account.
    private var mailboxList: [Int64: [MailboxInfo]] = [:]
    /// Ordered message ids by mailbox.
    private var contents: [Int64: [UInt64]] = [:]
    /// All messages by id.
    private var messagesByID: [UInt64: MessageRow] = [:]
    /// Undo closures by action id.
    private var undoActions: [Int64: () -> Void] = [:]
    /// The next action id.
    private var nextActionID: Int64 = 1
    /// Search hits by exact query.
    private var searchHits: [String: [UInt64]] = [:]
    /// Errors to throw from `sync`, by account id.
    private var syncErrors: [Int64: Error] = [:]
    /// Header details by message id (defaults are made up when absent).
    private var detailsByID: [UInt64: MessageDetailsInfo] = [:]
    /// The error `send` throws, if set.
    private var sendError: Error?
    /// The outbox, all accounts.
    private var outboxEntries: [(account: Int64, entry: OutboxEntry)] = []
    /// The next outbox id.
    private var nextOutboxID: Int64 = 100

    /// Attachment files by message id, in detail order.
    private var attachmentFiles: [UInt64: [AttachmentFile]] = [:]
    /// The address book for `suggestRecipients`.
    private var addressBook: [Person] = []

    /// Queries received by `suggestRecipients`, in order.
    private(set) var suggestionQueries: [String] = []
    /// Drafts received by `send`, in order.
    private(set) var sentDrafts: [DraftInfo] = []
    /// Outbox ids passed to `cancelSend`.
    private(set) var cancelledSends: [Int64] = []
    /// Markdown received by `previewMarkdown`, in order.
    private(set) var previewedMarkdown: [String] = []

    /// Bridge calls made on the main thread (should stay zero).
    private(set) var mainThreadCalls: Int = 0
    /// Names of the calls made, in order.
    private(set) var calls: [String] = []
    /// Passwords received by `sync`, by account id (tests check the lookup path).
    private(set) var syncPasswords: [Int64: String] = [:]

    // MARK: Setup

    /// Add an account.
    ///
    /// - Parameters:
    ///   - id: Account id.
    ///   - email: Address.
    ///   - canSync: Whether it has a server.
    ///   - displayName: The display name.
    ///   - signature: The signature in Markdown.
    func addAccount(id: Int64, email: String, canSync: Bool = true, displayName: String = "", signature: String = "") {
        locked {
            accountList.append(
                AccountInfo(id: id, email: email, displayName: displayName, signature: signature, canSync: canSync))
        }
    }

    /// Add a mailbox.
    ///
    /// - Parameters:
    ///   - id: Mailbox id.
    ///   - accountID: Owning account.
    ///   - name: Server name.
    ///   - kind: Special purpose.
    func addMailbox(id: Int64, accountID: Int64, name: String, kind: MailboxKind) {
        locked {
            mailboxList[accountID, default: []]
                .append(MailboxInfo(id: id, accountId: accountID, name: name, kind: kind, total: 0, unread: 0))
            contents[id] = []
        }
    }

    /// Add messages to a mailbox (appended, so newest first means add newest first).
    ///
    /// - Parameters:
    ///   - ids: Message ids.
    ///   - mailboxID: The mailbox.
    ///   - read: Whether they start read.
    func addMessages(_ ids: [UInt64], to mailboxID: Int64, read: Bool = false) {
        locked {
            for id in ids {
                messagesByID[id] = Self.row(id: id, read: read)
                contents[mailboxID, default: []].append(id)
            }
        }
    }

    /// Make a query return these message ids.
    ///
    /// - Parameters:
    ///   - query: The exact query.
    ///   - ids: The hits, best first.
    func setSearchHits(_ query: String, _ ids: [UInt64]) {
        locked { searchHits[query] = ids }
    }

    /// Set the header details of a message.
    ///
    /// - Parameters:
    ///   - details: The details.
    ///   - id: The message.
    func setDetails(_ details: MessageDetailsInfo, for id: UInt64) {
        locked { detailsByID[id] = details }
    }

    /// Set a message's attachment files (their positions match the details).
    ///
    /// - Parameters:
    ///   - files: The files.
    ///   - id: The message.
    func setAttachments(_ files: [AttachmentFile], for id: UInt64) {
        locked { attachmentFiles[id] = files }
    }

    /// Set the people `suggestRecipients` searches, best first.
    ///
    /// - Parameter people: The address book.
    func setAddressBook(_ people: [Person]) {
        locked { addressBook = people }
    }

    /// Make `send` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failSend(with error: Error?) {
        locked { sendError = error }
    }

    /// Make `sync` throw for an account.
    ///
    /// - Parameters:
    ///   - error: The error.
    ///   - accountID: The account.
    func failSync(with error: Error, for accountID: Int64) {
        locked { syncErrors[accountID] = error }
    }

    /// The current state of a message.
    ///
    /// - Parameter id: The message.
    /// - Returns: Its row, if it exists.
    func message(_ id: UInt64) -> MessageRow? {
        locked { messagesByID[id] }
    }

    /// The message ids in a mailbox.
    ///
    /// - Parameter mailboxID: The mailbox.
    /// - Returns: The ids, in order.
    func ids(in mailboxID: Int64) -> [UInt64] {
        locked { contents[mailboxID] ?? [] }
    }

    /// A test row.
    ///
    /// - Parameters:
    ///   - id: Message id.
    ///   - read: Read state.
    /// - Returns: The row.
    static func row(id: UInt64, read: Bool) -> MessageRow {
        MessageRow(
            id: id,
            threadId: Int64(id),
            date: 1_700_000_000 - Int64(id),
            subject: "Subject \(id)",
            fromName: "Sender \(id)",
            fromEmail: "sender\(id)@example.com",
            preview: "Preview \(id)",
            hasAttachments: false,
            isRead: read,
            isStarred: false,
            snippet: [],
            mailboxId: nil
        )
    }

    // MARK: MailService

    /// See `MailService.accounts()`.
    ///
    /// - Returns: The accounts.
    func accounts() throws -> [AccountInfo] {
        record("accounts") { accountList }
    }

    /// See `MailService.mailboxes(accountId:)`.
    ///
    /// - Returns: Mailboxes with live counts.
    func mailboxes(accountId: Int64) throws -> [MailboxInfo] {
        record("mailboxes") {
            (mailboxList[accountId] ?? []).map { mailbox in
                var counted: MailboxInfo = mailbox
                let ids: [UInt64] = contents[mailbox.id] ?? []
                counted.total = UInt32(ids.count)
                counted.unread = UInt32(ids.filter { messagesByID[$0]?.isRead == false }.count)
                return counted
            }
        }
    }

    /// See `MailService.messages(mailboxId:offset:limit:)`.
    ///
    /// - Returns: One window.
    func messages(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        record("messages") {
            let ids: [UInt64] = contents[mailboxId] ?? []
            return Self.window(ids, offset: offset, limit: limit).compactMap { row(id: $0, in: mailboxId) }
        }
    }

    /// See `MailService.search(query:offset:limit:)`.
    ///
    /// - Returns: One window of hits.
    func search(query: String, offset: UInt32, limit: UInt32) throws -> SearchResults {
        record("search") {
            let ids: [UInt64] = searchHits[query] ?? []
            let rows: [MessageRow] = Self.window(ids, offset: offset, limit: limit).compactMap { id in
                row(id: id, in: mailboxContaining(id)).map { row in
                    var hit: MessageRow = row
                    hit.snippet = [SnippetPart(text: "about ", highlighted: false), SnippetPart(text: query, highlighted: true)]
                    return hit
                }
            }
            return SearchResults(total: UInt64(ids.count), rows: rows)
        }
    }

    /// See `MailService.renderMessage(messageId:allowRemote:)`.
    ///
    /// - Returns: A tiny document.
    func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody {
        try recordThrowing("renderMessage") {
            guard messagesByID[messageId] != nil else {
                throw ShideError.NotFound(message: "no message \(messageId)")
            }
            return RenderedBody(document: "<p>Body \(messageId)</p>", hasRemoteContent: !allowRemote)
        }
    }

    /// See `MailService.inlineImage(messageId:contentId:)`.
    ///
    /// - Returns: Always `nil`.
    func inlineImage(messageId: UInt64, contentId: String) throws -> InlineImage? {
        record("inlineImage") { nil }
    }

    /// See `MailService.setRead(mailboxId:messageId:read:)`.
    ///
    /// - Returns: An action id or `nil`.
    func setRead(mailboxId: Int64, messageId: UInt64, read: Bool) throws -> Int64? {
        record("setRead") { changeFlag(messageId) { $0.isRead = read } read: { $0.isRead } }
    }

    /// See `MailService.setStarred(mailboxId:messageId:starred:)`.
    ///
    /// - Returns: An action id or `nil`.
    func setStarred(mailboxId: Int64, messageId: UInt64, starred: Bool) throws -> Int64? {
        record("setStarred") { changeFlag(messageId) { $0.isStarred = starred } read: { $0.isStarred } }
    }

    /// See `MailService.archive(mailboxId:messageId:)`.
    ///
    /// - Returns: An action id.
    func archive(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try recordThrowing("archive") { try moveOut(mailboxId: mailboxId, messageId: messageId) }
    }

    /// See `MailService.trash(mailboxId:messageId:)`.
    ///
    /// - Returns: An action id.
    func trash(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try recordThrowing("trash") { try moveOut(mailboxId: mailboxId, messageId: messageId) }
    }

    /// See `MailService.undo(actionId:)`.
    ///
    /// - Returns: Whether it was undone.
    func undo(actionId: Int64) throws -> Bool {
        record("undo") {
            guard let revert = undoActions.removeValue(forKey: actionId) else {
                return false
            }
            revert()
            return true
        }
    }

    /// See `MailService.sync(accountId:password:)`; fake, never networked.
    ///
    /// - Returns: An empty summary.
    func sync(accountId: Int64, password: String) throws -> SyncSummary {
        try recordThrowing("sync") {
            syncPasswords[accountId] = password
            if let error = syncErrors[accountId] {
                throw error
            }
            return SyncSummary(sent: 0, sendFailures: 0, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0)
        }
    }

    /// See `MailService.messageDetails(messageId:)`.
    ///
    /// - Returns: The set details, or details made from the row.
    func messageDetails(messageId: UInt64) throws -> MessageDetailsInfo {
        try recordThrowing("messageDetails") {
            if let details = detailsByID[messageId] {
                return details
            }
            guard let row = messagesByID[messageId] else {
                throw ShideError.NotFound(message: "no message \(messageId)")
            }
            return MessageDetailsInfo(
                from: [Person(name: row.fromName, email: row.fromEmail ?? "")],
                to: [Person(name: "Me", email: "me@example.com")],
                cc: [],
                subject: row.subject,
                attachments: [],
                mailboxId: mailboxContaining(messageId)
            )
        }
    }

    /// See `MailService.replyDraft(messageId:replyAll:)`.
    ///
    /// - Returns: A reply to the sender (and the cc'd people for reply all).
    func replyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo {
        try recordThrowing("replyDraft") {
            guard let row = messagesByID[messageId] else {
                throw ShideError.NotFound(message: "no message \(messageId)")
            }
            let cc: [String] = replyAll ? (detailsByID[messageId]?.cc.map(\.email) ?? ["carl@example.com"]) : []
            return DraftInfo(
                accountId: accountList.first?.id ?? 1,
                to: [row.fromEmail ?? ""],
                cc: cc,
                bcc: [],
                subject: "Re: \(row.subject)",
                markdown: "\n\n> quoted \(messageId)",
                inReplyTo: messageId
            )
        }
    }

    /// See `MailService.previewMarkdown(markdown:)`.
    ///
    /// - Returns: A tiny document wrapping the Markdown.
    func previewMarkdown(markdown: String) -> String {
        record("previewMarkdown") {
            previewedMarkdown.append(markdown)
            return "<p>\(markdown)</p>"
        }
    }

    /// See `MailService.send(draft:)`; fake, never sends. 
    ///
    /// - Returns: A new outbox id.
    func send(draft: DraftInfo) throws -> Int64 {
        try recordThrowing("send") {
            if let sendError {
                throw sendError
            }
            sentDrafts.append(draft)
            let id: Int64 = nextOutboxID
            nextOutboxID += 1
            let entry: OutboxEntry = OutboxEntry(id: id, subject: draft.subject, recipients: draft.to, status: .queued, error: nil)
            outboxEntries.append((draft.accountId, entry))
            return id
        }
    }

    /// See `MailService.cancelSend(outboxId:)`.
    ///
    /// - Returns: Whether the entry was still queued.
    func cancelSend(outboxId: Int64) throws -> Bool {
        record("cancelSend") {
            cancelledSends.append(outboxId)
            let before: Int = outboxEntries.count
            outboxEntries.removeAll { $0.entry.id == outboxId }
            return outboxEntries.count < before
        }
    }

    /// See `MailService.outbox(accountId:)`.
    ///
    /// - Returns: The account's entries.
    func outbox(accountId: Int64) throws -> [OutboxEntry] {
        record("outbox") { outboxEntries.filter { $0.account == accountId }.map(\.entry) }
    }

    /// See `MailService.smartMailboxes()`.
    ///
    /// - Returns: All seven smart mailboxes with counts from the fake's mailboxes.
    func smartMailboxes() throws -> [SmartMailboxInfo] {
        record("smartMailboxes") {
            let kinds: [SmartMailbox] = [.allInboxes, .starred, .drafts, .sent, .archive, .spam, .trash]
            return kinds.map { kind in
                let ids: [UInt64] = smartIDs(kind)
                let unread: Int = ids.filter { messagesByID[$0]?.isRead == false }.count
                return SmartMailboxInfo(kind: kind, total: UInt32(ids.count), unread: UInt32(unread))
            }
        }
    }

    /// See `MailService.smartMessages(kind:offset:limit:)`.
    ///
    /// - Returns: One window of the smart mailbox, each row naming its mailbox.
    func smartMessages(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        record("smartMessages") {
            Self.window(smartIDs(kind), offset: offset, limit: limit).compactMap { row(id: $0, in: mailboxContaining($0)) }
        }
    }

    /// See `MailService.attachment(messageId:index:)`.
    ///
    /// - Returns: The file at that position, or `nil`.
    func attachment(messageId: UInt64, index: UInt32) throws -> AttachmentFile? {
        record("attachment") {
            let files: [AttachmentFile] = attachmentFiles[messageId] ?? []
            return files.indices.contains(Int(index)) ? files[Int(index)] : nil
        }
    }

    /// See `MailService.suggestRecipients(typed:limit:)`.
    ///
    /// - Returns: Address-book people whose name or address contains the text.
    func suggestRecipients(typed: String, limit: UInt32) throws -> [Person] {
        record("suggestRecipients") {
            suggestionQueries.append(typed)
            let needle: String = typed.lowercased()
            let hits: [Person] = addressBook.filter {
                $0.email.lowercased().contains(needle) || ($0.name?.lowercased().contains(needle) ?? false)
            }
            return Array(hits.prefix(Int(limit)))
        }
    }

    // MARK: Helpers

    /// The message ids a smart mailbox gathers. Caller holds the lock.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: The ids, in mailbox order.
    private func smartIDs(_ kind: SmartMailbox) -> [UInt64] {
        let all: [MailboxInfo] = mailboxList.values.flatMap { $0 }.sorted { $0.id < $1.id }
        func ids(_ kinds: Set<MailboxKind>) -> [UInt64] {
            all.filter { kinds.contains($0.kind) }.flatMap { contents[$0.id] ?? [] }
        }
        switch kind {
        case .allInboxes: return ids([.inbox])
        case .starred: return all.flatMap { contents[$0.id] ?? [] }.filter { messagesByID[$0]?.isStarred == true }
        case .drafts: return ids([.drafts])
        case .sent: return ids([.sent])
        case .archive: return ids([.archive, .all])
        case .spam: return ids([.junk])
        case .trash: return ids([.trash])
        }
    }

    /// The first mailbox holding a message. Caller holds the lock.
    ///
    /// - Parameter id: The message.
    /// - Returns: The mailbox id, or `nil`.
    private func mailboxContaining(_ id: UInt64) -> Int64? {
        contents.keys.sorted().first { contents[$0]?.contains(id) == true }
    }

    /// A message row naming its mailbox. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - mailbox: The mailbox to name.
    /// - Returns: The row, or `nil` when unknown.
    private func row(id: UInt64, in mailbox: Int64?) -> MessageRow? {
        guard var row = messagesByID[id] else {
            return nil
        }
        row.mailboxId = mailbox
        return row
    }

    /// Run `body` under the lock.
    ///
    /// - Parameter body: The work.
    /// - Returns: What `body` returned.
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Record a call, then run it under the lock.
    ///
    /// - Parameters:
    ///   - name: The call name.
    ///   - body: The work.
    /// - Returns: What `body` returned.
    private func record<T>(_ name: String, _ body: () -> T) -> T {
        locked {
            calls.append(name)
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            return body()
        }
    }

    /// Record a throwing call, then run it under the lock.
    ///
    /// - Parameters:
    ///   - name: The call name.
    ///   - body: The work.
    /// - Returns: What `body` returned.
    /// - Throws: What `body` threw.
    private func recordThrowing<T>(_ name: String, _ body: () throws -> T) throws -> T {
        try locked {
            calls.append(name)
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            return try body()
        }
    }

    /// Change a flag and register its undo. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - change: The change.
    ///   - read: Reads the flag, to detect no-ops and to restore.
    /// - Returns: The action id, or `nil` when nothing changed.
    private func changeFlag(_ id: UInt64, _ change: (inout MessageRow) -> Void, read: (MessageRow) -> Bool) -> Int64? {
        guard var row = messagesByID[id] else {
            return nil
        }
        let before: MessageRow = row
        change(&row)
        guard read(row) != read(before) else {
            return nil
        }
        messagesByID[id] = row
        let actionID: Int64 = nextActionID
        nextActionID += 1
        undoActions[actionID] = { [unowned self] in messagesByID[id] = before }
        return actionID
    }

    /// Take a message out of a mailbox and register its undo. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - messageId: The message.
    /// - Returns: The action id.
    /// - Throws: `ShideError.NotFound` when the message is not there.
    private func moveOut(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        guard let index = contents[mailboxId]?.firstIndex(of: messageId) else {
            throw ShideError.NotFound(message: "message \(messageId) not in mailbox \(mailboxId)")
        }
        contents[mailboxId]?.remove(at: index)
        let actionID: Int64 = nextActionID
        nextActionID += 1
        undoActions[actionID] = { [unowned self] in contents[mailboxId]?.insert(messageId, at: index) }
        return actionID
    }

    /// Slice a window out of an id list.
    ///
    /// - Parameters:
    ///   - ids: All ids.
    ///   - offset: Ids to skip.
    ///   - limit: Ids to return at most.
    /// - Returns: The window.
    private static func window(_ ids: [UInt64], offset: UInt32, limit: UInt32) -> [UInt64] {
        let start: Int = min(Int(offset), ids.count)
        let end: Int = min(start + Int(limit), ids.count)
        return Array(ids[start..<end])
    }
}
