import Foundation

/// How a logged event ended (Figma "Activity row" Status variants).
public enum ActivityStatus: String, Codable, CaseIterable, Sendable {
    /// It finished: icon/check in status/success.
    case done
    /// A step still in flight: icon/refresh in text/accent.
    case running
    /// It failed: icon/alert, the text in status/danger, a "Details" link.
    case error
}

/// What the details block under an error row shows.
public struct ActivityErrorDetail: Codable, Equatable, Sendable {
    /// The server the error came from, when the app knows it; for a lost
    /// Undo, where the messages are now ("still in Archive").
    public var host: String?
    /// The raw server or system message; for a lost Undo, the messages'
    /// subjects, or nothing once they were taken out (`ActivityLog.forgetLostUndoSubjects`).
    public var message: String
    /// Whether the user can fix it (a refused sign-in): the block offers "Fix".
    public var fixable: Bool

    /// Create a detail.
    ///
    /// - Parameters:
    ///   - host: The server, if known, or where a lost Undo left the messages.
    ///   - message: The raw message, or the subjects of a lost Undo.
    ///   - fixable: Whether "Fix" is offered.
    public init(host: String? = nil, message: String, fixable: Bool) {
        self.host = host
        self.message = message
        self.fixable = fixable
    }
}

/// One finished event in the Activity log.
///
/// Holds only what the wording needs: never message bodies,
/// correspondents' addresses, passwords or tokens. An error keeps the raw
/// server message as its detail, a lost Undo the subjects of its messages.
public struct ActivityEntry: Codable, Equatable, Identifiable, Sendable {
    /// Identifies the entry (error details open by id).
    public let id: UUID
    /// When it happened.
    public let time: Date
    /// The account it concerns, if any.
    public let accountID: Int64?
    /// The account's name when it happened (the account may be removed later).
    public let accountName: String?
    /// How it ended.
    public let status: ActivityStatus
    /// What happened ("New mail in Inbox", "Sign-in failed").
    public let text: String
    /// The short result on the right ("3 messages", "0.6 s"), if any.
    public let result: String?
    /// The error details, for errors that have them.
    public let detail: ActivityErrorDetail?

    /// Create an entry.
    ///
    /// - Parameters:
    ///   - id: Its identity (a new one by default).
    ///   - time: When it happened.
    ///   - accountID: The account, if any.
    ///   - accountName: The account's name, if any.
    ///   - status: How it ended.
    ///   - text: What happened.
    ///   - result: The short result, if any.
    ///   - detail: The error details, if any.
    public init(
        id: UUID = UUID(), time: Date, accountID: Int64?, accountName: String?, status: ActivityStatus, text: String,
        result: String?, detail: ActivityErrorDetail?
    ) {
        self.id = id
        self.time = time
        self.accountID = accountID
        self.accountName = accountName
        self.status = status
        self.text = text
        self.result = result
        self.detail = detail
    }
}

/// What a running operation is doing.
public enum ActivityTask: CaseIterable, Equatable, Sendable {
    /// Downloading messages (first sync or catch-up).
    case downloading
    /// Adding messages to the search index.
    case indexing
    /// Indexing messages for search by meaning (embedding them).
    case meaning
    /// Downloading the model behind search by meaning.
    case searchModel

    /// The task text, in the download banner's wording.
    public var title: String {
        switch self {
        case .downloading:
            return "Downloading messages"
        case .indexing:
            return "Indexing"
        case .meaning:
            return "Preparing search by meaning"
        case .searchModel:
            return "Downloading search model"
        }
    }

    /// The verb of the first count ("18,204 downloaded").
    var doneWord: String {
        switch self {
        case .downloading, .searchModel:
            return "downloaded"
        case .indexing, .meaning:
            return "indexed"
        }
    }
}

/// One operation in the RUNNING section (Figma "Activity progress").
public struct ActivityOperation: Equatable, Identifiable, Sendable {
    /// The account, or `nil` for work that belongs to none (indexing meaning, the search model).
    public let accountID: Int64?
    /// The account's name, or `nil` without an account.
    public let accountName: String?
    /// What it does.
    public let task: ActivityTask
    /// Items done.
    public let done: UInt64
    /// Items in all (done plus remaining).
    public let total: UInt64
    /// Why the operation waits ("Paused on battery"), or `nil` while it runs.
    public let hold: String?

    /// Create an operation.
    ///
    /// - Parameters:
    ///   - accountID: The account, if it belongs to one.
    ///   - accountName: Its name.
    ///   - task: What it does.
    ///   - done: Items done.
    ///   - total: Items in all.
    ///   - hold: Why it waits, if it does.
    public init(
        accountID: Int64?, accountName: String?, task: ActivityTask, done: UInt64, total: UInt64, hold: String? = nil
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.task = task
        self.done = done
        self.total = total
        self.hold = hold
    }

    /// Identifies the row: the account (if any) and the task.
    public var id: String {
        "\(accountID.map(String.init) ?? "-").\(task)"
    }

    /// The share done, 0…1, for the track's fill.
    public var fraction: Double {
        total == 0 ? 0 : min(1, Double(done) / Double(total))
    }

    /// "18,204 downloaded · 194,676 remaining"; a waiting operation says why
    /// in place of the done count ("Paused on battery · 194,676 remaining").
    /// The search model's download counts bytes: "198 MB of 487 MB".
    ///
    /// - Parameter locale: The locale for the digit grouping.
    /// - Returns: The counts.
    public func counts(locale: Locale = .current) -> String {
        if task == .searchModel {
            return SearchModelText.counts(done: done, total: total)
        }
        let remaining: UInt64 = total > done ? total - done : 0
        if let hold {
            return "\(hold) · \(ActivityFormat.count(remaining, locale: locale)) remaining"
        }
        return "\(ActivityFormat.count(done, locale: locale)) \(task.doneWord) · "
            + "\(ActivityFormat.count(remaining, locale: locale)) remaining"
    }

    /// The downloads in flight: running syncs whose counts are known and not complete, in start order.
    ///
    /// - Parameter progress: The sync progress.
    /// - Returns: The operations.
    @MainActor
    public static func downloads(from progress: SyncProgress) -> [ActivityOperation] {
        progress.order.compactMap { progress.accounts[$0] }.compactMap { state in
            guard state.phase == .running, let done = state.done, let total = state.total, done < total else {
                return nil
            }
            return ActivityOperation(
                accountID: state.accountID, accountName: state.accountName, task: .downloading, done: done, total: total)
        }
    }
}

/// Indexing progress of the account being synced, from samples of the
/// store's unindexed count: the largest backlog seen is the total.
public struct IndexingProgress: Equatable, Sendable {
    /// The account being synced.
    public let accountID: Int64
    /// Its name.
    public let accountName: String
    /// The largest unindexed count seen.
    private(set) var backlog: UInt64 = 0
    /// The latest unindexed count.
    private(set) var remaining: UInt64 = 0

    /// Start tracking an account's round.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    public init(accountID: Int64, accountName: String) {
        self.accountID = accountID
        self.accountName = accountName
    }

    /// Record a sample.
    ///
    /// - Parameter unindexed: Messages not yet in the index.
    public mutating func record(unindexed: UInt64) {
        backlog = max(backlog, unindexed)
        remaining = unindexed
    }

    /// The operation to show, or `nil` when nothing waits to be indexed.
    public var operation: ActivityOperation? {
        guard remaining > 0 else {
            return nil
        }
        return ActivityOperation(
            accountID: accountID, accountName: accountName, task: .indexing, done: backlog - remaining, total: backlog)
    }
}
