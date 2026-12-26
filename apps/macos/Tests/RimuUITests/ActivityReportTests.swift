import RimuCore
import XCTest

@testable import RimuUI

/// The Activity log for a bug report: known phrases and numbers only.
final class ActivityReportTests: XCTestCase {
    /// Gregorian, UTC.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }
    /// The locale of the counts.
    private let locale: Locale = Locale(identifier: "en_US")
    /// 30 November 2026, 14:05 UTC.
    private let now: Date = Date(timeIntervalSince1970: 1_796_047_500)

    /// An entry some minutes ago.
    ///
    /// - Parameters:
    ///   - minutes: How long ago.
    ///   - account: The account's id.
    ///   - name: Its name.
    ///   - status: How it ended.
    ///   - text: What happened.
    ///   - result: The result.
    ///   - message: The error's message.
    /// - Returns: The entry.
    private func entry(
        _ minutes: Double, account: Int64? = 7, name: String? = "Robin", status: ActivityStatus = .done, _ text: String,
        result: String? = nil, message: String? = nil
    ) -> ActivityEntry {
        ActivityEntry(
            time: now.addingTimeInterval(-60 * minutes), accountID: account, accountName: name, status: status, text: text,
            result: result,
            detail: message.map { ActivityErrorDetail(host: "mail.secret.example", message: $0, fixable: false) })
    }

    /// The lines of the design: the time, what happened, a number for the
    /// account, then the reason or the result.
    func testLines() {
        let text: String = ActivityReport.text(
            operations: [ActivityOperation(accountID: 9, accountName: "Work", task: .downloading, done: 10, total: 30)],
            entries: [
                entry(3, status: .error, "Sync failed: timed out after 30 s while reading", message: nil),
                entry(4, account: 9, name: "Work", "Synced", result: "24 new · 0.6 s"),
                entry(7, status: .error, "Couldn't send 1 message", message: "550 5.1.1 <anna@secret.example> unknown"),
                entry(8, account: nil, name: "Old", status: .error, "Couldn't delete the sign-in from the Keychain"),
                entry(9, account: nil, name: nil, "Updated the tracker list", result: "1,204 trackers · 0.8 s"),
                entry(60 * 24, "Signed in", result: "1.2 s"),
            ], accountIDs: [7, 9], now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(
            text,
            """
            Running: Downloading messages · Account 2 · 10 downloaded · 20 remaining
            14:02 Sync failed · Account 1 · timed out
            14:01 Synced · Account 2 · 24 new · 0.6 s
            13:58 Couldn't send 1 message · Account 1 · refused (550)
            13:57 Couldn't delete the sign-in from the Keychain · Account 3
            13:56 Updated the tracker list · 1,204 trackers · 0.8 s
            2026-11-29 14:05 Signed in · Account 1 · 1.2 s
            """)
    }

    /// Everything the app itself logs is known, also what the bulk actions
    /// say, and none of it takes a name along.
    func testEveryWordingIsKnownAndNamesNothing() {
        let secret: String = "Zebra <zebra@secret.example> 12"
        let servers: ServerInfo = ServerInfo(
            imapHost: "imap.secret.example", imapPort: 993, smtpHost: "smtp.secret.example", smtpPort: 587)
        let failures: [SyncFailure] = [.signIn, .offline, .missingSecret(email: secret), .other(message: secret)]
        var entries: [ActivityEntry] = failures.flatMap { failure in
            [servers, nil].flatMap { known in
                ActivityEvents.syncRound(
                    accountID: 1, accountName: secret, outcome: .failed(failure, message: secret), duration: .seconds(1),
                    servers: known, sendErrors: [], now: now, locale: locale)
            }
        }
        entries += ActivityEvents.syncRound(
            accountID: 1, accountName: secret,
            outcome: .synced(
                SyncSummary(
                    sent: 1200, sendFailures: 2, newMessages: 3, actionsApplied: 0, actionsRejected: 0, indexed: 1000,
                    sendError: secret)),
            duration: .seconds(1), servers: servers, sendErrors: [secret], now: now, locale: locale)
        entries += ActivityEvents.ruleRuns(
            [
                RuleRun(ruleId: 1, name: secret, matched: 1, acted: 1, skipped: nil),
                RuleRun(ruleId: 1, name: secret, matched: 0, acted: 0, skipped: .labelMissing(name: secret)),
                RuleRun(ruleId: 1, name: secret, matched: 0, acted: 0, skipped: .folderMissing(name: nil)),
            ], accountID: 1, accountName: secret, now: now, locale: locale)
        entries.append(
            ActivityEvents.ruleRunFailed(name: secret, message: secret, accountID: 1, accountName: secret, now: now))
        entries.append(ActivityEvents.secretNotDeleted(accountName: secret, reason: secret, now: now))
        for move: ActivityMove in [.archive, .trash, .spam, .notSpam] {
            entries.append(
                ActivityEvents.moved(
                    move, conversation: true, accountID: 1, accountName: secret, duration: .seconds(1), now: now))
        }
        for count: Int64 in [1, 1200] {
            let missing: ActivityEntry? = ActivityEvents.sentCopiesUnreadable(
                accountID: 1, accountName: secret, unreadable: Set(1...count), logged: [], now: now, locale: locale)
            entries.append(contentsOf: [missing].compactMap { $0 })
        }
        for count in [1, 1200] {
            entries.append(
                ActivityEvents.copiesLeft(
                    accountID: 1, accountName: secret, folder: secret, count: count, now: now, locale: locale))
        }
        for action: LostUndoAction in [.moveBack, .removeLabel, .addLabel] {
            for count in [1, 1200] {
                let group: LostUndoGroup = LostUndoGroup(
                    action: action, target: secret, foundIn: secret, subjects: Array(repeating: secret, count: count))
                entries.append(
                    ActivityEvents.lostUndo(accountID: 1, accountName: secret, group: group, now: now, locale: locale))
            }
        }
        entries.append(ActivityEvents.meaningFailed(reason: secret, now: now))
        entries.append(ActivityEvents.searchModelFailed(reason: secret, now: now))
        entries.append(ActivityEvents.searchModelDownloaded(bytes: 487_352_505, now: now))
        entries.append(ActivityEvents.meaningIndexed(messages: 9_870, now: now, locale: locale))
        let actions: [BulkAction] = [
            .archive, .trash, .spam, .notSpam, .move(folder: secret), .addLabel(name: secret),
            .removeLabel(name: secret, leavesList: false), .markRead, .markUnread, .star, .unstar,
        ]
        for action in actions {
            for count in [1, 3] {
                entries.append(entry(1, action.label(count: count), result: "0.3 s"))
                entries.append(entry(1, action.label(count: count, of: .message)))
            }
        }
        for subject: DeletionSubject in [.trash, .messages(1), .messages(3), .conversations(3)] {
            entries.append(entry(1, DeletionText.done(subject, messages: 1200, locale: locale)))
        }
        XCTAssertGreaterThan(entries.count, 60)
        for entry in entries {
            let line: String = ActivityReport.text(
                operations: [], entries: [entry], accountIDs: [], now: now, calendar: calendar, locale: locale)
            XCTAssertFalse(line.lowercased().contains("zebra"), line)
            XCTAssertFalse(line.contains("secret"), line)
            XCTAssertFalse(line.contains("@"), line)
            XCTAssertFalse(line.contains("Other event"), "\(entry.text) is not known")
            if let result = entry.result {
                XCTAssertNotNil(ActivityReport.result(result), result)
            }
        }
    }

    /// Words nobody listed are left out, also when they start like a known phrase.
    func testUnknownWordsAreLeftOut() {
        XCTAssertEqual(ActivityReport.what("Mail from anna@secret.example"), "Other event")
        XCTAssertEqual(ActivityReport.what("Archived Anna"), "Other event")
        XCTAssertEqual(ActivityReport.what("Sent 3 messages\nto Anna"), "Other event")
        XCTAssertNil(ActivityReport.result("3 messages to Anna"))
    }

    /// Reasons come down to known phrases; a port is no SMTP code.
    func testReasons() {
        let cases: [(message: String, isSending: Bool, says: String)] = [
            ("network error: connection refused (smtp.secret.example:587)", true, "connection refused"),
            ("SMTP error: 552 too big for anna@secret.example", true, "refused (552)"),
            ("Code: 550, Enhanced code: 5.1.1, Message: no anna@secret.example", true, "refused (550)"),
            ("SMTP error: Unexpected reply: Code: 450, Enhanced code: 4.2.0, Message: later", true, "refused (450)"),
            ("550 5.1.1 the connection timed out for Anna", true, "refused (550)"),
            ("SMTP error: timed out after 450 seconds", true, "timed out"),
            ("SMTP error: 450 seconds without an answer: timed out", true, "timed out"),
            ("SMTP error: 550 messages wait", true, "SMTP error"),
            ("Quota 550 of Anna", true, "other error"),
            ("Quota 550 of Anna", false, "other error"),
            ("May have been delivered; check Sent before retrying. timed out", true, "may have been delivered"),
            ("login failed: [AUTHENTICATIONFAILED] Invalid credentials", false, "sign-in refused"),
            ("HTTP 503 from the tracker list server", false, "HTTP 503"),
            ("TLS error: bad certificate for mail.secret.example", false, "no secure connection"),
            ("Anna says no", true, "other error"),
        ]
        for item in cases {
            XCTAssertEqual(ActivityReport.reason(item.message, isSending: item.isSending), item.says, item.message)
        }
    }

    /// At most a hundred lines, running work included, the newest entries,
    /// and nothing for an empty log.
    func testLimits() {
        let many: [ActivityEntry] = (0..<250).map { entry(Double($0), "Signed in") }
        let text: String = ActivityReport.text(
            operations: [], entries: many, accountIDs: [], now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(text.split(separator: "\n").count, ActivityReport.limit)
        XCTAssertTrue(text.hasPrefix("14:05 "))
        for (running, history) in [(1, 99), (30, 70), (120, 0)] {
            let operations: [ActivityOperation] = (0..<running).map {
                ActivityOperation(accountID: Int64($0), accountName: "A", task: .downloading, done: 1, total: 2)
            }
            let lines: [Substring] = ActivityReport.text(
                operations: operations, entries: many, accountIDs: [], now: now, calendar: calendar, locale: locale
            ).split(separator: "\n")
            XCTAssertEqual(lines.count, ActivityReport.limit)
            XCTAssertEqual(lines.filter { !$0.hasPrefix("Running: ") }.count, history)
        }
        XCTAssertEqual(ActivityReport.text(operations: [], entries: [], accountIDs: [1]), "")
    }
}
