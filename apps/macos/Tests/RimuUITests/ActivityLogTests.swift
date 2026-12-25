import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The Activity log model: wording, formatting, filters, error details,
/// retention and persistence (Figma "12 · Activity").
@MainActor
final class ActivityLogTests: XCTestCase {
    /// A fixed calendar in UTC so day grouping does not depend on the machine.
    private let calendar: Calendar = {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// 2026-11-30 09:42:10 UTC.
    private let now: Date = Date(timeIntervalSince1970: 1_796_031_730)
    /// English formatting.
    private let locale: Locale = Locale(identifier: "en_US")

    /// An entry at `now` minus some seconds.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - secondsAgo: How long before `now`.
    ///   - account: The account id.
    ///   - status: The status.
    ///   - detail: The error detail.
    /// - Returns: The entry.
    private func entry(
        _ text: String, secondsAgo: TimeInterval = 0, account: Int64? = 1, status: ActivityStatus = .done,
        detail: ActivityErrorDetail? = nil
    ) -> ActivityEntry {
        ActivityEntry(
            time: now.addingTimeInterval(-secondsAgo), accountID: account, accountName: account.map { "Account \($0)" },
            status: status, text: text, result: nil, detail: detail)
    }

    /// A log over memory storage with the fixed clock.
    ///
    /// - Parameter storage: The storage.
    /// - Returns: The log.
    private func makeLog(_ storage: MemoryActivityLogStorage = MemoryActivityLogStorage()) -> ActivityLog {
        ActivityLog(storage: storage, now: { [now] in now })
    }

    // MARK: Formatting

    /// Times, counts, durations, sizes and the footer read as in the frames.
    func testFormatting() {
        XCTAssertEqual(ActivityFormat.time(now, calendar: calendar), "09:42:10")
        XCTAssertEqual(ActivityFormat.count(18_204, locale: locale), "18,204")
        XCTAssertEqual(ActivityFormat.duration(.milliseconds(600)), "0.6 s")
        XCTAssertEqual(ActivityFormat.duration(.milliseconds(2_140)), "2.1 s")
        XCTAssertEqual(ActivityFormat.duration(.milliseconds(20)), "0.0 s")
        XCTAssertNil(ActivityFormat.actionDuration(.milliseconds(49)), "would read 0.0 s: no result")
        XCTAssertEqual(ActivityFormat.actionDuration(.milliseconds(50)), "0.1 s")
        XCTAssertEqual(ActivityFormat.actionDuration(.milliseconds(300)), "0.3 s")
        XCTAssertEqual(ActivityFormat.messages(3, locale: locale), "3 messages")
        XCTAssertEqual(ActivityFormat.messages(1, locale: locale), "1 message")
        XCTAssertEqual(ActivityFormat.bytes(6_200_000_000, locale: locale), "6.2 GB")
        XCTAssertEqual(
            ActivityFormat.storageLine(StorageStats(messages: 1_204_388, unindexed: 0, bytes: 6_200_000_000), locale: locale),
            "1,204,388 messages · 6.2 GB on this Mac")
    }

    /// Day headers: today, yesterday, then the short date (with the year outside this year).
    func testDayTitles() {
        let day: TimeInterval = 86_400
        XCTAssertEqual(ActivityFormat.dayTitle(.log, day: now, now: now, calendar: calendar, locale: locale), "LOG · TODAY")
        XCTAssertEqual(
            ActivityFormat.dayTitle(.log, day: now.addingTimeInterval(-day), now: now, calendar: calendar, locale: locale),
            "LOG · YESTERDAY")
        XCTAssertEqual(
            ActivityFormat.dayTitle(.log, day: now.addingTimeInterval(-3 * day), now: now, calendar: calendar, locale: locale),
            "LOG · NOV 27")
        XCTAssertEqual(
            ActivityFormat.dayTitle(.errors, day: now, now: now, calendar: calendar, locale: locale), "ERRORS · TODAY")
        XCTAssertEqual(
            ActivityFormat.dayTitle(.log, day: now.addingTimeInterval(-365 * day), now: now, calendar: calendar, locale: locale),
            "LOG · NOV 30, 2025")
    }

    /// Running operations use the download banner's wording.
    func testOperationWording() {
        let download: ActivityOperation = ActivityOperation(
            accountID: 1, accountName: "Work", task: .downloading, done: 18_204, total: 212_880)
        XCTAssertEqual(download.task.title, "Downloading messages")
        XCTAssertEqual(download.counts(locale: locale), "18,204 downloaded · 194,676 remaining")
        XCTAssertEqual(download.fraction, 18_204 / 212_880, accuracy: 0.0001)
        let indexing: ActivityOperation = ActivityOperation(
            accountID: 2, accountName: "Personal", task: .indexing, done: 4_120, total: 9_870)
        XCTAssertEqual(indexing.task.title, "Indexing")
        XCTAssertEqual(indexing.counts(locale: locale), "4,120 indexed · 5,750 remaining")
        for task in ActivityTask.allCases {
            XCTAssertFalse(task.title.isEmpty)
        }
    }

    /// Downloads come from running syncs with counts that are not complete.
    func testDownloadsFromSyncProgress() {
        let progress: SyncProgress = SyncProgress()
        let work: AccountInfo = AccountInfo(
            id: 1, email: "w@example.com", username: "w@example.com", displayName: "Work", signature: "", canSync: true, auth: .password, usesLabels: false, addresses: [])
        let home: AccountInfo = AccountInfo(
            id: 2, email: "h@example.com", username: "h@example.com", displayName: "", signature: "", canSync: true, auth: .password, usesLabels: false, addresses: [])
        progress.started(work, isFirst: true)
        progress.started(home, isFirst: false)
        XCTAssertTrue(ActivityOperation.downloads(from: progress).isEmpty, "no counts yet")
        progress.record(accountID: 1, mailbox: "INBOX", done: 10, total: 100)
        progress.record(accountID: 2, mailbox: "INBOX", done: 5, total: 5)
        XCTAssertEqual(
            ActivityOperation.downloads(from: progress),
            [ActivityOperation(accountID: 1, accountName: "Work", task: .downloading, done: 10, total: 100)])
    }

    /// Indexing progress counts down from the largest backlog seen in the round.
    func testIndexingProgress() {
        var indexing: IndexingProgress = IndexingProgress(accountID: 2, accountName: "Personal")
        XCTAssertNil(indexing.operation)
        indexing.record(unindexed: 9_870)
        XCTAssertEqual(indexing.operation?.done, 0)
        indexing.record(unindexed: 5_750)
        XCTAssertEqual(
            indexing.operation, ActivityOperation(accountID: 2, accountName: "Personal", task: .indexing, done: 4_120, total: 9_870))
        indexing.record(unindexed: 0)
        XCTAssertNil(indexing.operation, "nothing left to index")
    }

    // MARK: Events

    /// The servers of a test account.
    private let servers: ServerInfo = ServerInfo(
        imapHost: "imap.fastmail.com", imapPort: 993, smtpHost: "smtp.fastmail.com", smtpPort: 465)

    /// One account's sync call as entries, with the fixed clock and locale.
    ///
    /// - Parameters:
    ///   - outcome: How the call ended.
    ///   - servers: The account's servers, if known.
    ///   - sendErrors: The outbox's error texts.
    /// - Returns: The entries.
    private func round(_ outcome: SyncRoundOutcome, servers: ServerInfo? = nil, sendErrors: [String] = [])
        -> [ActivityEntry]
    {
        ActivityEvents.syncRound(
            accountID: 3, accountName: "OSS", outcome: outcome, duration: .milliseconds(400), servers: servers,
            sendErrors: sendErrors, now: now, locale: locale)
    }

    /// A summary with only some counts set.
    ///
    /// - Returns: The summary.
    private func summary(
        sent: UInt32 = 0, sendFailures: UInt32 = 0, new: UInt32 = 0, applied: UInt32 = 0, rejected: UInt32 = 0,
        indexed: UInt32 = 0
    ) -> SyncSummary {
        SyncSummary(
            sent: sent, sendFailures: sendFailures, newMessages: new, actionsApplied: applied, actionsRejected: rejected,
            indexed: indexed)
    }

    /// A successful round logs sends, the sync and indexing, in the order the round does them.
    func testSyncRoundWording() {
        let ok: [ActivityEntry] = round(.synced(summary(sent: 1, new: 2, indexed: 1_000)))
        XCTAssertEqual(ok.map(\.text), ["Sent 1 message", "Synced", "Indexed 1,000 messages"])
        XCTAssertEqual(ok.map(\.result), [nil, "2 new · 0.4 s", nil])
        XCTAssertEqual(Set(ok.map(\.status)), [.done])

        let twoNew: [ActivityEntry] = round(.synced(summary(new: 2)))
        XCTAssertEqual(twoNew.map(\.text), ["Synced"])
        XCTAssertEqual(twoNew.first?.result, "2 new · 0.4 s")
    }

    /// A round that changed nothing logs nothing; one that only replayed
    /// actions keeps its "Synced" row.
    func testQuietRoundIsNotLogged() {
        XCTAssertTrue(round(.synced(summary())).isEmpty)
        XCTAssertEqual(round(.synced(summary(applied: 1))).map(\.text), ["Synced"])
        XCTAssertEqual(round(.synced(summary(rejected: 1))).map(\.text), ["Synced"])
        XCTAssertEqual(round(.synced(summary(indexed: 5))).map(\.text), ["Synced", "Indexed 5 messages"])
    }

    /// Refused sends: the outbox's errors as the detail, from the SMTP host when known.
    func testFailedSends() {
        let failed: [ActivityEntry] = round(
            .synced(summary(sendFailures: 2)), servers: servers, sendErrors: ["550 mailbox unavailable"])
        XCTAssertEqual(failed.map(\.text), ["Couldn't send 2 messages", "Synced"])
        XCTAssertEqual(failed.first?.status, .error)
        XCTAssertEqual(
            failed.first?.detail,
            ActivityErrorDetail(host: "smtp.fastmail.com", message: "550 mailbox unavailable", fixable: false))
        XCTAssertNil(round(.synced(summary(sendFailures: 1)), sendErrors: ["x"]).first?.detail?.host)
    }

    /// Mail that could not be handed to the outgoing server at all: an error
    /// row with the core's text from the SMTP host, and the round still logs
    /// its sync. A delivery pass logs the same row.
    func testSendErrorIsLoggedWhileTheRoundGoesOn() {
        var failing: SyncSummary = summary(new: 1)
        failing.sendError = "SMTP: connection refused"
        let entries: [ActivityEntry] = round(.synced(failing), servers: servers)
        XCTAssertEqual(entries.map(\.text), ["Couldn't send", "Synced"])
        XCTAssertEqual(entries.first?.status, .error)
        XCTAssertEqual(
            entries.first?.detail,
            ActivityErrorDetail(host: "smtp.fastmail.com", message: "SMTP: connection refused", fixable: false))

        var quietButFailing: SyncSummary = summary()
        quietButFailing.sendError = "SMTP: connection refused"
        XCTAssertFalse(ActivityEvents.isQuiet(quietButFailing))

        let pass: [ActivityEntry] = ActivityEvents.delivery(
            accountID: 1, accountName: "Work",
            outcome: .delivered(
                DeliverySummary(
                    sent: 0, sendFailures: 0, actionsApplied: 1, actionsRejected: 0,
                    sendError: "SMTP: connection refused")),
            duration: .milliseconds(400), servers: servers, sendErrors: [], now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(pass.map(\.text), ["Couldn't send"])
        XCTAssertEqual(pass.first?.detail?.message, "SMTP: connection refused")
    }

    /// Failures: an unreachable server names its host when known, else the
    /// status line's wording; details carry the IMAP host.
    func testSyncFailureWording() {
        let offline: [ActivityEntry] = round(.failed(.offline, message: "timed out"), servers: servers)
        XCTAssertEqual(offline.map(\.text), ["Couldn't reach imap.fastmail.com"])
        XCTAssertEqual(offline.first?.detail, ActivityErrorDetail(host: "imap.fastmail.com", message: "timed out", fixable: false))
        XCTAssertEqual(
            ActivityFormat.detailText(offline[0]), "OSS · imap.fastmail.com\ntimed out", "the account and host, as in the frame")

        let unknown: [ActivityEntry] = round(.failed(.offline, message: "timed out"))
        XCTAssertEqual(unknown.map(\.text), ["Offline, will retry"])
        XCTAssertEqual(unknown.first?.detail, ActivityErrorDetail(message: "timed out", fixable: false))

        let signIn: [ActivityEntry] = round(.failed(.signIn, message: "invalid_grant"), servers: servers)
        XCTAssertEqual(signIn.map(\.text), ["Sign-in failed"])
        XCTAssertEqual(signIn.first?.detail, ActivityErrorDetail(host: "imap.fastmail.com", message: "invalid_grant", fixable: true))

        let missing: [ActivityEntry] = round(.failed(.missingSecret(email: "o@example.com"), message: nil), servers: servers)
        XCTAssertEqual(missing.map(\.text), ["No saved sign-in for o@example.com"])
        XCTAssertNil(missing.first?.detail, "no server message to show")
    }

    /// Live events: new mail, a dropped connection, a refused sign-in.
    func testLiveEventWording() {
        let mail: ActivityEntry? = ActivityEvents.newMail(accountID: 1, accountName: "Work", count: 3, now: now, locale: locale)
        XCTAssertEqual(mail?.text, "New mail in Inbox")
        XCTAssertEqual(mail?.result, "3 messages")
        XCTAssertNil(ActivityEvents.newMail(accountID: 1, accountName: "Work", count: 0, now: now, locale: locale))

        let dropped: ActivityEntry = ActivityEvents.pushDropped(
            accountID: 1, accountName: "Work", host: "imap.fastmail.com", error: "reset", now: now)
        XCTAssertEqual(dropped.text, "Couldn't reach imap.fastmail.com")
        XCTAssertEqual(dropped.detail, ActivityErrorDetail(host: "imap.fastmail.com", message: "reset", fixable: false))
        let droppedUnknown: ActivityEntry = ActivityEvents.pushDropped(
            accountID: 1, accountName: "Work", host: nil, error: "reset", now: now)
        XCTAssertEqual(droppedUnknown.text, "Offline, will retry")
        XCTAssertEqual(droppedUnknown.detail, ActivityErrorDetail(message: "reset", fixable: false))

        let refused: ActivityEntry = ActivityEvents.pushSignInFailed(
            accountID: 1, accountName: "Work", host: "imap.fastmail.com", error: "no", now: now)
        XCTAssertEqual(refused.text, "Sign-in failed")
        XCTAssertEqual(refused.detail, ActivityErrorDetail(host: "imap.fastmail.com", message: "no", fixable: true))
    }

    /// User actions and sign-ins: what happened, then the duration.
    func testActionWording() {
        let archived: ActivityEntry = ActivityEvents.moved(
            .archive, conversation: true, accountID: 1, accountName: "Work", duration: .milliseconds(300), now: now)
        XCTAssertEqual(archived.text, "Archived 1 conversation")
        XCTAssertEqual(archived.result, "0.3 s")
        XCTAssertNil(
            ActivityEvents.moved(.archive, conversation: true, accountID: 1, accountName: "Work", duration: .milliseconds(10), now: now)
                .result, "a duration under 0.05 s is left out")
        XCTAssertEqual(
            ActivityEvents.moved(.archive, conversation: false, accountID: 1, accountName: "Work", duration: .zero, now: now).text,
            "Archived 1 message")
        XCTAssertEqual(
            ActivityEvents.moved(.trash, conversation: true, accountID: 1, accountName: "Work", duration: .zero, now: now).text,
            "Moved 1 conversation to Trash")
        let signedIn: ActivityEntry = ActivityEvents.signedIn(
            accountID: 1, accountName: "Work", duration: .milliseconds(1_200), now: now)
        XCTAssertEqual(signedIn.text, "Signed in")
        XCTAssertEqual(signedIn.result, "1.2 s")
    }

    // MARK: Filters and sections

    /// All shows running and the log by day; Running only the running
    /// section; Errors only error rows under ERRORS headers.
    func testFiltersAndSections() async {
        let log: ActivityLog = makeLog()
        await log.load()
        log.record(entry("Signed in", secondsAgo: 2 * 86_400))
        log.record(entry("Sign-in failed", secondsAgo: 86_400, account: 3, status: .error))
        log.record(entry("Synced", secondsAgo: 60, account: 2))
        log.record(entry("New mail in Inbox", secondsAgo: 10))

        XCTAssertTrue(log.showsRunning)
        let all: [ActivitySection] = log.sections(calendar: calendar, locale: locale)
        XCTAssertEqual(all.map(\.title), ["LOG · TODAY", "LOG · YESTERDAY", "LOG · NOV 28"])
        XCTAssertEqual(all.first?.entries.map(\.text), ["New mail in Inbox", "Synced"])
        XCTAssertEqual(log.errorCount, 1)

        log.filter = .running
        XCTAssertTrue(log.showsRunning)
        XCTAssertTrue(log.sections(calendar: calendar, locale: locale).isEmpty)

        log.filter = .errors
        XCTAssertFalse(log.showsRunning)
        let errors: [ActivitySection] = log.sections(calendar: calendar, locale: locale)
        XCTAssertEqual(errors.map(\.title), ["ERRORS · YESTERDAY"])
        XCTAssertEqual(errors.first?.entries.map(\.text), ["Sign-in failed"])

        log.filter = .all
        log.accountFilter = 2
        XCTAssertEqual(log.sections(calendar: calendar, locale: locale).flatMap(\.entries).map(\.text), ["Synced"])
        XCTAssertEqual(log.errorCount, 0, "the count follows the account filter")
        for filter in ActivityFilter.allCases {
            XCTAssertFalse(filter.title.isEmpty)
        }
    }

    /// Details open under an error row and close again; only errors with details open.
    func testErrorDetailsToggle() async {
        let log: ActivityLog = makeLog()
        let failed: ActivityEntry = entry(
            "Sign-in failed", status: .error, detail: ActivityErrorDetail(message: "invalid_grant", fixable: true))
        let done: ActivityEntry = entry("Synced")
        log.record(done)
        log.record(failed)
        XCTAssertFalse(log.isExpanded(failed.id))
        log.toggleDetails(failed.id)
        XCTAssertTrue(log.isExpanded(failed.id))
        log.toggleDetails(failed.id)
        XCTAssertFalse(log.isExpanded(failed.id))
        log.toggleDetails(done.id)
        XCTAssertFalse(log.isExpanded(done.id), "a row without details does not open")
        XCTAssertEqual(ActivityFormat.detailText(failed), "Account 1\ninvalid_grant")
        let withHost: ActivityEntry = entry(
            "Sign-in failed", status: .error,
            detail: ActivityErrorDetail(host: "accounts.google.com", message: "invalid_grant", fixable: true))
        XCTAssertEqual(ActivityFormat.detailText(withHost), "Account 1 · accounts.google.com\ninvalid_grant")
    }

    /// The same error repeating for an account is logged once until something else happens.
    func testRepeatedErrorsAreLoggedOnce() {
        let log: ActivityLog = makeLog()
        let detail: ActivityErrorDetail = ActivityErrorDetail(message: "reset", fixable: false)
        log.record(entry("Offline, will retry", status: .error, detail: detail))
        log.record(entry("Offline, will retry", status: .error, detail: detail))
        log.record(entry("Offline, will retry", account: 2, status: .error, detail: detail))
        XCTAssertEqual(log.entries.count, 2)
        log.record(entry("Synced"))
        log.record(entry("Offline, will retry", status: .error, detail: detail))
        XCTAssertEqual(log.entries.count, 4)
    }

    // MARK: Retention and storage

    /// Entries older than seven days are dropped at load and when appending,
    /// and the storage is rewritten without them.
    func testRetention() async {
        let storage: MemoryActivityLogStorage = MemoryActivityLogStorage(entries: [
            entry("Old", secondsAgo: 8 * 86_400), entry("Recent", secondsAgo: 6 * 86_400),
        ])
        let log: ActivityLog = makeLog(storage)
        await log.load()
        XCTAssertEqual(log.entries.map(\.text), ["Recent"])
        XCTAssertEqual(storage.stored.map(\.text), ["Recent"])
        log.record(entry("New"))
        XCTAssertEqual(storage.stored.map(\.text), ["Recent", "New"], "appended oldest first, like the file")

        var later: Date = now.addingTimeInterval(2 * 86_400)
        let moving: ActivityLog = ActivityLog(storage: storage, now: { later })
        await moving.load()
        later = later.addingTimeInterval(1)
        moving.record(
            ActivityEntry(
                time: later, accountID: 1, accountName: "Work", status: .done, text: "Later", result: nil, detail: nil))
        XCTAssertEqual(moving.entries.map(\.text), ["Later", "New"])
        XCTAssertEqual(storage.stored.map(\.text), ["New", "Later"])
    }

    /// The file storage writes JSON Lines, reads them back and rewrites on replace.
    func testFileStorage() throws {
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rimu-activity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage: FileActivityLogStorage = FileActivityLogStorage(directory: directory)
        XCTAssertEqual(storage.load(), [])
        let first: ActivityEntry = entry("Signed in")
        let second: ActivityEntry = entry(
            "Sign-in failed", status: .error, detail: ActivityErrorDetail(host: "h", message: "m", fixable: true))
        storage.append(first)
        storage.append(second)
        storage.flush()
        let text: String = try String(contentsOf: directory.appendingPathComponent(FileActivityLogStorage.fileName), encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertEqual(FileActivityLogStorage(directory: directory).load(), [first, second])
        storage.replace(with: [second])
        storage.flush()
        XCTAssertEqual(FileActivityLogStorage(directory: directory).load(), [second])
        try "not json\n".appendLine(to: directory.appendingPathComponent(FileActivityLogStorage.fileName))
        XCTAssertEqual(FileActivityLogStorage(directory: directory).load(), [second], "a damaged line is skipped")
    }

    // MARK: Plain text

    /// Copy log renders the visible sections as plain text, error details included.
    func testPlainText() {
        let log: ActivityLog = makeLog()
        log.record(
            ActivityEntry(
                time: now.addingTimeInterval(-15), accountID: 3, accountName: "OSS", status: .error, text: "Sign-in failed",
                result: nil, detail: ActivityErrorDetail(host: "accounts.google.com", message: "invalid_grant", fixable: true)))
        log.record(
            ActivityEntry(
                time: now, accountID: 1, accountName: "Work", status: .done, text: "New mail in Inbox", result: "3 messages",
                detail: nil))
        let operations: [ActivityOperation] = [
            ActivityOperation(accountID: 1, accountName: "Work", task: .downloading, done: 18_204, total: 212_880)
        ]
        let text: String = ActivityFormat.plainText(
            operations: log.showsRunning ? operations : nil, sections: log.sections(calendar: calendar, locale: locale),
            calendar: calendar, locale: locale)
        XCTAssertEqual(
            text,
            """
            RUNNING
            Work  Downloading messages  18,204 downloaded · 194,676 remaining

            LOG · TODAY
            09:42:10  Work  New mail in Inbox  3 messages
            09:41:55  OSS  Error: Sign-in failed
                      OSS · accounts.google.com
                      invalid_grant

            """)
        log.filter = .errors
        XCTAssertFalse(
            ActivityFormat.plainText(
                operations: nil, sections: log.sections(calendar: calendar, locale: locale), calendar: calendar, locale: locale
            ).contains("New mail"))
        XCTAssertEqual(
            ActivityFormat.plainText(operations: [], sections: [], calendar: calendar, locale: locale),
            "RUNNING\nNothing running\n")
    }

    /// The text to copy or export follows the account and segment filters;
    /// a closed error's details stay with their account.
    func testVisibleTextFollowsTheFilters() {
        let log: ActivityLog = makeLog()
        log.record(
            ActivityEntry(
                time: now.addingTimeInterval(-15), accountID: 3, accountName: "OSS", status: .error, text: "Sign-in failed",
                result: nil,
                detail: ActivityErrorDetail(host: "mail.example.org", message: "no user robin@example.org", fixable: true)))
        for (id, name) in [(Int64(1), "Work"), (Int64(3), "OSS")] {
            log.record(
                ActivityEntry(
                    time: now, accountID: id, accountName: name, status: .done, text: "New mail in Inbox", result: nil,
                    detail: nil))
        }
        let operations: [ActivityOperation] = [
            ActivityOperation(accountID: 1, accountName: "Work", task: .downloading, done: 1, total: 2)
        ]
        func text() -> String { log.visibleText(operations: operations, calendar: calendar, locale: locale) }

        XCTAssertTrue(text().contains("Work") && text().contains("OSS") && text().contains("RUNNING"))
        XCTAssertTrue(text().contains("robin@example.org"), "details are kept while their row is closed")
        log.accountFilter = 1
        XCTAssertFalse(text().contains("OSS") || text().contains("example.org"))
        log.filter = .errors
        XCTAssertEqual(text(), "", "Work has no errors")
        log.accountFilter = 3
        XCTAssertTrue(text().contains("robin@example.org"))
        XCTAssertFalse(text().contains("New mail") || text().contains("Work"))
        log.filter = .running
        XCTAssertTrue(text().hasPrefix("RUNNING\n"))
        XCTAssertFalse(text().contains("Sign-in failed"))
        XCTAssertFalse(text().contains("Work"), "OSS is selected, and only Work is downloading")
        log.filter = .all
        XCTAssertFalse(text().contains("Work"))
        log.accountFilter = 1
        XCTAssertTrue(text().contains("Downloading"))

        /// The report under the same filters.
        func report() -> String {
            log.reportText(operations: operations, accountIDs: [1, 2, 3], calendar: calendar, locale: locale)
        }
        XCTAssertTrue(report().contains("Downloading messages · Account 1"))
        XCTAssertFalse(report().contains("Account 2") || report().contains("Account 3"))
        XCTAssertTrue(log.showsAnything(operations: operations))
        log.accountFilter = 99
        XCTAssertEqual(report(), "")
        XCTAssertFalse(log.showsAnything(operations: operations))
    }
}

extension String {
    /// Append this text to a file (test helper).
    ///
    /// - Parameter url: The file.
    /// - Throws: When the file cannot be opened.
    fileprivate func appendLine(to url: URL) throws {
        let handle: FileHandle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(utf8))
    }
}
