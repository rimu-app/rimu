import Foundation
import RimuCore

/// Feeding the Activity log from what the app observes, and the window's
/// live parts (running operations, the footer's storage line).
extension AppModel {
    /// Time between samples of the store while the Activity window is open.
    static let activitySampleInterval: Duration = .seconds(3)

    /// The name of an account for the log, or `nil` when it is not known.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Its name.
    func accountName(_ accountID: Int64) -> String? {
        sidebar.accounts.first { $0.id == accountID }.map(AccountText.name(of:))
    }

    /// Log one account's sync call: sends, the sync, indexing, or the failure,
    /// then what the account's rules did with the new mail and the Undos that
    /// had to be given up.
    /// Refused sends take the outbox's error texts as their details.
    ///
    /// - Parameter report: What the call did.
    func logSync(_ report: SyncReport) async {
        var sendErrors: [String] = []
        if case .synced(let summary) = report.outcome, summary.sendFailures > 0 {
            let service: MailService = self.service
            let accountID: Int64 = report.accountID
            let entries: [OutboxEntry] = (try? await Background.run { try service.outbox(accountId: accountID) }) ?? []
            sendErrors = entries.compactMap { entry in
                switch entry.status {
                case .failed:
                    return entry.error
                case .queued, .sending, .sent:
                    return nil
                }
            }
        }
        let entries: [ActivityEntry] = ActivityEvents.syncRound(
            accountID: report.accountID, accountName: report.accountName, outcome: report.outcome,
            duration: report.duration, servers: await activityServers(for: report.accountID), sendErrors: sendErrors,
            now: Date())
        for entry in entries {
            activity.record(entry)
        }
        if case .synced(let summary) = report.outcome {
            // A round sends what its rules queued by itself; only the lines are left to write.
            logRuleRuns(summary.rules, accountID: report.accountID)
            let unreadable: Set<Int64> = Set(summary.sentCopiesUnreadable)
            if let entry = ActivityEvents.sentCopiesUnreadable(
                accountID: report.accountID, accountName: report.accountName, unreadable: unreadable,
                logged: sentCopiesUnreadable[report.accountID] ?? [], now: Date())
            {
                activity.record(entry, isNew: true)
            }
            sentCopiesUnreadable[report.accountID, default: []].formUnion(unreadable)
            await logCopiesLeft(in: summary.copiesLeft, report: report)
            await tellLostUndos(summary.lostUndos, accountID: report.accountID, accountName: report.accountName)
        }
    }

    /// Log the folders in which moves left second copies of messages, one
    /// line for each folder that is still there.
    ///
    /// - Parameters:
    ///   - mailboxIDs: The folders, one for each copy.
    ///   - report: The sync call that found them.
    private func logCopiesLeft(in mailboxIDs: [Int64], report: SyncReport) async {
        guard !mailboxIDs.isEmpty else {
            return
        }
        let service: MailService = self.service
        let accountID: Int64 = report.accountID
        let folders: [MailboxInfo] =
            (try? await Background.run { try service.mailboxes(accountId: accountID) }) ?? []
        for folder in folders {
            let count: Int = mailboxIDs.count { $0 == folder.id }
            guard count > 0 else {
                continue
            }
            activity.record(
                ActivityEvents.copiesLeft(
                    accountID: accountID, accountName: report.accountName,
                    folder: MailboxOrdering.displayName(of: folder), count: count, now: Date()),
                isNew: true)
        }
    }

    /// Log a core event: new inbox mail, a dropped live connection, a refused sign-in.
    ///
    /// - Parameter event: The event.
    func logEvent(_ event: CoreEvent) async {
        switch event {
        case .mailChanged(let accountID, let newMessages):
            if let entry = ActivityEvents.newMail(
                accountID: accountID, accountName: accountName(accountID) ?? "", count: newMessages, now: Date())
            {
                activity.record(entry)
            }
        case .pushDisconnected(let accountID, let error, _):
            let host: String? = await activityServers(for: accountID).flatMap { ActivityEvents.host($0.imapHost) }
            activity.record(
                ActivityEvents.pushDropped(
                    accountID: accountID, accountName: accountName(accountID) ?? "", host: host, error: error, now: Date()))
        case .pushLoginFailed(let accountID, let error):
            let host: String? = await activityServers(for: accountID).flatMap { ActivityEvents.host($0.imapHost) }
            activity.record(
                ActivityEvents.pushSignInFailed(
                    accountID: accountID, accountName: accountName(accountID) ?? "", host: host, error: error, now: Date()))
        case .pushConnecting, .pushConnected:
            // Connecting and a working connection are the normal course; only a loss is logged.
            return
        case .syncProgress:
            // Progress shows in the RUNNING section; it is not a finished event.
            return
        case .rulesRan:
            // Logged where the queued actions are delivered (`rulesRan(_:accountID:refreshes:)`).
            return
        }
    }

    /// An account's configured servers, for naming hosts in the log: looked
    /// up off the main thread the first time, then cached (also when the
    /// account has none). A failed lookup is not cached.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The servers, or `nil` when none are configured or the lookup failed.
    func activityServers(for accountID: Int64) async -> ServerInfo? {
        if let cached = activityServerCache[accountID] {
            return cached
        }
        let service: MailService = self.service
        do {
            let servers: ServerInfo? = try await Background.run { try service.accountServers(accountId: accountID) }
            activityServerCache[accountID] = .some(servers)
            return servers
        } catch {
            return nil
        }
    }

    /// Log an archive or a move to Trash.
    ///
    /// - Parameters:
    ///   - move: Archive or trash.
    ///   - conversation: Whether a whole conversation moved.
    ///   - mailboxID: The mailbox it moved from (gives the account).
    ///   - duration: How long the call took.
    func logMove(_ move: ActivityMove, conversation: Bool, mailboxID: Int64, duration: Duration) {
        let account: AccountInfo? = sidebar.account(owning: mailboxID)
        activity.record(
            ActivityEvents.moved(
                move, conversation: conversation, accountID: account?.id, accountName: account.map(AccountText.name(of:)),
                duration: duration, now: Date()))
    }

    /// Log "Signed in" after onboarding checked an account's sign-in.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - duration: How long the check took.
    func logSignedIn(_ accountID: Int64, duration: Duration) {
        activity.record(
            ActivityEvents.signedIn(
                accountID: accountID, accountName: accountName(accountID) ?? "", duration: duration, now: Date()))
    }

    /// The RUNNING section: downloads in flight, indexing while sampled, the
    /// search model while it downloads, then indexing for search by meaning
    /// while messages wait for it.
    public var activityOperations: [ActivityOperation] {
        if let pinned = activity.snapshotOperations {
            return pinned
        }
        var operations: [ActivityOperation] = ActivityOperation.downloads(from: sync.progress)
        if let indexing = activity.indexing?.operation {
            operations.append(indexing)
        }
        if let download = activity.searchModel?.operation {
            operations.append(download)
        }
        if let meaning = activity.meaning {
            operations.append(meaning.operation)
        }
        return operations
    }

    /// The account's position in the sidebar, for its icon.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The index, or `nil` for an account no longer there.
    public func accountIndex(_ accountID: Int64?) -> Int? {
        guard let accountID else {
            return nil
        }
        return sidebar.accounts.firstIndex { $0.id == accountID }
    }

    /// Measure the store's statistics for the footer, off the main thread,
    /// and remember them for the next launch. While a measurement runs,
    /// another call waits for it instead of walking the store again.
    public func refreshStorageStats() async {
        if let running = activity.statsMeasurement {
            await running.value
            return
        }
        let service: MailService = self.service
        let memory: StorageStatsMemory = activity.statsMemory
        let measurement: Task<Void, Never> = Task { [weak self] in
            let stats: StorageStats? = try? await Background.run(qos: .utility) {
                let stats: StorageStats = try service.storageStats()
                memory.save(stats)
                return stats
            }
            if let stats {
                self?.activity.storage = stats
            }
            self?.activity.statsMeasurement = nil
        }
        activity.statsMeasurement = measurement
        await measurement.value
    }

    /// Show the statistics remembered from the last measurement, read off
    /// the main thread, unless newer ones are already shown.
    public func restoreStorageStats() async {
        let memory: StorageStatsMemory = activity.statsMemory
        let remembered: StorageStats? = await Background.value { memory.load() }
        if activity.storage == nil, let remembered {
            activity.storage = remembered
        }
    }

    /// Read the message counts, which walks no files, off the main thread:
    /// they replace the counts of the statistics shown (the size is kept),
    /// or stand alone in the footer while there are no statistics yet.
    public func refreshMessageCount() async {
        let service: MailService = self.service
        guard let counts = try? await Background.run({ try service.messageCounts() }) else {
            return
        }
        activity.messageCount = counts.messages
        if let storage = activity.storage {
            activity.storage = StorageStats(messages: counts.messages, unindexed: counts.unindexed, bytes: storage.bytes)
        }
    }

    /// While the Activity window is open (run it from the window's task; it
    /// ends when cancelled): read the message count at once and measure the
    /// footer's statistics without holding the samples back, sample indexing
    /// of the account being synced, and measure the statistics again after
    /// each round.
    public func trackActivityWindow() async {
        await refreshMessageCount()
        Task { [weak self] in await self?.refreshStorageStats() }
        var wasSyncing: Bool = sync.isSyncing
        while !Task.isCancelled {
            await sampleActivity(wasSyncing: wasSyncing)
            wasSyncing = sync.isSyncing
            do {
                try await Task.sleep(for: Self.activitySampleInterval)
            } catch {
                break
            }
        }
        activity.indexing = nil
    }

    /// One sample: during a sync, the unindexed count for the account being
    /// synced; when a round has just ended, the footer's statistics. A sample
    /// during a sync reads only the message counts (`messageCounts`) and
    /// keeps the size on disk, which is measured again when the round ends:
    /// measuring it walks every file of the store.
    ///
    /// - Parameter wasSyncing: Whether a round ran at the previous sample.
    func sampleActivity(wasSyncing: Bool) async {
        // The store's unindexed count is not per account: attribute it only
        // when exactly one account is syncing.
        guard sync.isSyncing, sync.syncingAccounts.count == 1, let accountID = sync.syncingAccounts.first else {
            activity.indexing = nil
            if wasSyncing && !sync.isSyncing {
                await refreshStorageStats()
            }
            return
        }
        let service: MailService = self.service
        guard let counts = try? await Background.run({ try service.messageCounts() }) else {
            return
        }
        if let storage = activity.storage {
            activity.storage = StorageStats(messages: counts.messages, unindexed: counts.unindexed, bytes: storage.bytes)
        }
        var indexing: IndexingProgress = IndexingProgress(accountID: accountID, accountName: accountName(accountID) ?? "")
        if let current = activity.indexing, current.accountID == accountID {
            indexing = current
        }
        indexing.record(unindexed: counts.unindexed)
        activity.indexing = indexing
    }

    /// Write the Activity window's text to a file, off the main thread. A
    /// failure leaves what was there.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - destination: The file to write.
    /// - Returns: Whether the file was written (a notice says why not).
    @discardableResult
    func saveActivityText(_ text: String, to destination: URL) async -> Bool {
        do {
            try await Background.run {
                try text.write(to: destination, atomically: true, encoding: .utf8)
            }
            return true
        } catch {
            notice = "Could not save the log: \(ErrorText.describe(error))"
            return false
        }
    }
}
