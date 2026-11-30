import Foundation
import ShideCore
import XCTest

@testable import ShideUI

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
            id: 1, email: "w@example.com", displayName: "Work", signature: "", canSync: true, auth: .password, usesLabels: false)
        let home: AccountInfo = AccountInfo(
            id: 2, email: "h@example.com", displayName: "", signature: "", canSync: true, auth: .password, usesLabels: false)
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

    /// A successful round logs sends, the sync and indexing; failures log errors.
    func testSyncRoundWording() {
        let summary: SyncSummary = SyncSummary(
            sent: 1, sendFailures: 0, newMessages: 2, actionsApplied: 0, actionsRejected: 0, indexed: 1_000)
        let ok: [ActivityEntry] = ActivityEvents.syncRound(
            accountID: 1, accountName: "Work", outcome: .synced(summary), duration: .milliseconds(400), sendErrors: [],
            now: now, locale: locale)
        XCTAssertEqual(ok.map(\.text), ["Sent 1 message", "Synced", "Indexed 1,000 messages"], "in the order the round does them")
        XCTAssertEqual(ok.map(\.result), [nil, "2 new · 0.4 s", nil])
        XCTAssertEqual(Set(ok.map(\.status)), [.done])

        let refused: SyncSummary = SyncSummary(
            sent: 0, sendFailures: 2, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0)
        let failedSends: [ActivityEntry] = ActivityEvents.syncRound(
            accountID: 1, accountName: "Work", outcome: .synced(refused), duration: .milliseconds(100),
            sendErrors: ["550 mailbox unavailable"], now: now, locale: locale)
        XCTAssertEqual(failedSends.map(\.text), ["Couldn't send 2 messages", "Synced"])
        XCTAssertEqual(failedSends.first?.status, .error)
        XCTAssertEqual(failedSends.first?.detail?.message, "550 mailbox unavailable")
        XCTAssertEqual(failedSends.first?.detail?.fixable, false)

        let signIn: [ActivityEntry] = ActivityEvents.syncRound(
            accountID: 3, accountName: "OSS", outcome: .failed(.signIn, message: "invalid_grant: Token has been expired"),
            duration: .milliseconds(100), sendErrors: [], now: now, locale: locale)
        XCTAssertEqual(signIn.map(\.text), ["Sign-in failed"])
        XCTAssertEqual(signIn.first?.detail, ActivityErrorDetail(message: "invalid_grant: Token has been expired", fixable: true))

        let offline: [ActivityEntry] = ActivityEvents.syncRound(
            accountID: 3, accountName: "OSS", outcome: .failed(.offline, message: "timed out"),
            duration: .milliseconds(100), sendErrors: [], now: now, locale: locale)
        XCTAssertEqual(offline.map(\.text), ["Offline, will retry"])
        XCTAssertEqual(offline.first?.detail?.fixable, false)

        let missing: [ActivityEntry] = ActivityEvents.syncRound(
            accountID: 3, accountName: "OSS", outcome: .failed(.missingSecret(email: "o@example.com"), message: nil),
            duration: .milliseconds(100), sendErrors: [], now: now, locale: locale)
        XCTAssertEqual(missing.map(\.text), ["No saved sign-in for o@example.com"])
        XCTAssertNil(missing.first?.detail, "no server message to show")
    }

    /// Live events: new mail, a dropped connection, a refused sign-in.
    func testLiveEventWording() {
        let mail: ActivityEntry? = ActivityEvents.newMail(accountID: 1, accountName: "Work", count: 3, now: now, locale: locale)
        XCTAssertEqual(mail?.text, "New mail in Inbox")
        XCTAssertEqual(mail?.result, "3 messages")
        XCTAssertNil(ActivityEvents.newMail(accountID: 1, accountName: "Work", count: 0, now: now, locale: locale))
        let dropped: ActivityEntry = ActivityEvents.pushDropped(accountID: 1, accountName: "Work", error: "reset", now: now)
        XCTAssertEqual(dropped.text, "Offline, will retry")
        XCTAssertEqual(dropped.detail, ActivityErrorDetail(message: "reset", fixable: false))
        let refused: ActivityEntry = ActivityEvents.pushSignInFailed(accountID: 1, accountName: "Work", error: "no", now: now)
        XCTAssertEqual(refused.text, "Sign-in failed")
        XCTAssertEqual(refused.detail?.fixable, true)
    }

    /// User actions and sign-ins: what happened, then the duration.
    func testActionWording() {
        let archived: ActivityEntry = ActivityEvents.moved(
            .archive, conversation: true, accountID: 1, accountName: "Work", duration: .milliseconds(300), now: now)
        XCTAssertEqual(archived.text, "Archived 1 conversation")
        XCTAssertEqual(archived.result, "0.3 s")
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
            .appendingPathComponent("shide-activity-\(UUID().uuidString)", isDirectory: true)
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
