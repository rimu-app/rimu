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
    func addAccount(id: Int64, email: String, canSync: Bool = true) {
        locked {
            accountList.append(AccountInfo(id: id, email: email, displayName: "", signature: "", canSync: canSync))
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
            snippet: []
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
            return Self.window(ids, offset: offset, limit: limit).compactMap { messagesByID[$0] }
        }
    }

    /// See `MailService.search(query:offset:limit:)`.
    ///
    /// - Returns: One window of hits.
    func search(query: String, offset: UInt32, limit: UInt32) throws -> SearchResults {
        record("search") {
            let ids: [UInt64] = searchHits[query] ?? []
            let rows: [MessageRow] = Self.window(ids, offset: offset, limit: limit).compactMap { id in
                messagesByID[id].map { row in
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

    // MARK: Helpers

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
