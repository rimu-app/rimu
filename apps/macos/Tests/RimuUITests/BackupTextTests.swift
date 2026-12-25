import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The wording of backup, import and recovery.
final class BackupTextTests: XCTestCase {
    /// British English, whose dates read like the design's.
    private let locale: Locale = Locale(identifier: "en_GB")

    /// Today at a time.
    private func today(_ hour: Int, _ minute: Int) throws -> Date {
        try XCTUnwrap(Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()))
    }

    /// The row's line, with and without a backup.
    func testLastBackup() throws {
        XCTAssertEqual(BackupText.lastBackup(try today(9, 12), locale: locale), "Last backup today at 09:12")
        XCTAssertEqual(BackupText.lastBackup(nil), "No backup yet")
    }

    /// The dialog names the date and the kinds the file has, in the design's order.
    func testSummary() throws {
        let made: Date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9)))
        /// The text for some numbers.
        func text(_ counts: BackupCounts) -> String {
            BackupText.summary(of: FakeBackupStore.contents(createdAt: made, counts: counts), locale: locale)
        }
        XCTAssertEqual(
            text(FakeBackupStore.counts(rules: 12, templates: 8, signatures: 3, savedSearches: 5, drafts: 2)),
            "From 12 Dec 2026. 12 rules, 8 templates, 3 signatures, 5 saved searches, 2 drafts.")
        XCTAssertEqual(
            text(FakeBackupStore.counts(rules: 1, savedSearches: 1)), "From 12 Dec 2026. 1 rule, 1 saved search.")
        XCTAssertEqual(text(FakeBackupStore.counts()), "From 12 Dec 2026.")
    }

    /// An export is named after its day.
    func testExportFileName() throws {
        let utc: TimeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(
            BackupText.exportFileName(on: Date(timeIntervalSince1970: 1_798_156_800), timeZone: utc),
            "Rimu backup 2026-12-25.rimubackup")
    }

    /// The banner about held messages, for one and for more.
    func testHeldBanner() {
        XCTAssertEqual(
            BackupText.heldBanner(count: 3),
            BannerContent(
                kind: .info, title: "3 unsent messages are in the Outbox", detail: "They may have been sent already.",
                action: "Show"))
        XCTAssertEqual(BackupText.heldBanner(count: 1).title, "1 unsent message is in the Outbox")
        XCTAssertEqual(BackupText.heldBanner(count: 1).detail, "It may have been sent already.")
    }

    /// The recovery windows' texts, as in the design, and without a backup.
    func testStartProblems() throws {
        let damaged: StartProblem = .damaged(backup: try today(9, 12))
        XCTAssertEqual(damaged.title, "Rimu can’t open its database")
        XCTAssertEqual(
            damaged.detail(locale: locale),
            "The file is damaged. Mail downloads again from the server. Rules, templates, signatures and drafts come "
                + "from the backup of today at 09:12.")
        XCTAssertEqual(damaged.actionTitle, "Restore")
        XCTAssertEqual(
            StartProblem.damaged(backup: nil).detail(),
            "The file is damaged. Mail downloads again from the server. Rules, templates, signatures and drafts are "
                + "restored if they can be read.")
        XCTAssertEqual(StartProblem.newerVersion.title, "Database from a newer Rimu")
        XCTAssertEqual(StartProblem.newerVersion.detail(), "Update Rimu to open it.")
        XCTAssertEqual(StartProblem.newerVersion.actionTitle, "Check for Updates")
        XCTAssertEqual(StartProblem.diskFull.title, "Not enough disk space")
        XCTAssertEqual(StartProblem.diskFull.detail(), "Rimu needs about 200 MB to start.")
        XCTAssertEqual(StartProblem.diskFull.actionTitle, "Try Again")
    }

    /// Every failure has a short reason; only an unknown one shows the core's words.
    func testEveryFailureHasAReason() {
        let failures: [BackupFailure] = [
            .NotABackup(message: "x"), .BackupTooNew(message: "x"), .BackupDamaged(message: "x"), .TooLarge(message: "x"),
            .NothingToBackUp(message: "x"), .NotDamaged(message: "x"), .DatabaseDamaged(message: "x"),
            .NewerVersion(message: "x"), .NoPermission(message: "x"), .DiskFull(message: "x"), .InUse(message: "x"),
        ]
        XCTAssertEqual(Set(failures.map(\.reason)).count, failures.count)
        XCTAssertFalse(failures.map(\.reason).contains("x"))
        XCTAssertEqual(BackupFailure.reason(of: BackupFailure.Storage(message: "disk I/O error")), "disk I/O error")
    }
}
