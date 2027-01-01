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

    /// The dialog counts unsent messages and says, a line apart, what is missing from the file.
    func testSummaryOfAnIncompleteBackup() throws {
        let made: Date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9)))
        let counts: BackupCounts = FakeBackupStore.counts(rules: 12, templates: 8, signatures: 3, drafts: 2, outbox: 1)
        /// The text when something is missing.
        func text(_ without: BackupLosses) -> String {
            BackupText.summary(of: FakeBackupStore.contents(createdAt: made, counts: counts, without: without), locale: locale)
        }
        let holds: String = "From 12 Dec 2026. 12 rules, 8 templates, 3 signatures, 2 drafts, 1 unsent message."
        XCTAssertEqual(text(BackupLosses()), holds)
        XCTAssertEqual(text(BackupLosses(draftAttachments: 2)), "\(holds)\n\nMissing: 2 attachments.")
        XCTAssertEqual(
            text(BackupLosses(draftAttachments: 1, outgoingMessages: 1, templateFiles: 1)),
            "\(holds)\n\nMissing: 1 unsent message, 2 attachments.")
    }

    /// The banner after an export: the reason only when it holds for every file, else just the names.
    func testExportBanner() {
        /// The banner for some files left out.
        func banner(_ files: [OmittedFile]) -> BannerContent? {
            BackupText.exportBanner(for: FakeBackupStore.contents(omittedFiles: files), locale: locale)
        }
        let plan: OmittedFile = OmittedFile(name: "site-plan.mov", reason: .tooLarge)
        XCTAssertNil(banner([]))
        XCTAssertEqual(
            banner([plan, OmittedFile(name: "tour.mov", reason: .tooLarge)]),
            BannerContent(
                kind: .info, title: "Backup saved without 2 files", detail: "Larger than 100 MB: site-plan.mov, tour.mov",
                action: ""))
        XCTAssertEqual(banner([plan])?.title, "Backup saved without 1 file")
        let shared: [OmittedFile] = ["Offer", "Welcome", ""].map {
            OmittedFile(name: "terms.pdf", reason: .unreadable, owner: $0)
        }
        XCTAssertEqual(
            banner(shared + [OmittedFile(name: "a.txt", reason: .unreadable, owner: "Offer")])?.detail,
            "Missing: terms.pdf (Offer), terms.pdf (Welcome), terms.pdf, a.txt")
        let others: [(reason: OmissionReason, words: String)] = [
            (.overTotal, "Over 1 GB together"), (.overCount, "Over 10,000 files"), (.unreadable, "Missing"),
        ]
        for (reason, words) in others {
            XCTAssertEqual(banner([OmittedFile(name: "a.txt", reason: reason)])?.detail, "\(words): a.txt")
            XCTAssertEqual(
                banner([OmittedFile(name: "", reason: reason), plan])?.detail,
                "Larger than 100 MB: site-plan.mov. \(words): (no subject)")
        }
    }

    /// The banner after an export that left thousands of files out takes no
    /// noticeable time, whether their names are shared or not.
    func testExportBannerForManyFiles() {
        let count: Int = 20_000
        let files: [OmittedFile] = (0..<count).map { index in
            OmittedFile(name: "\(index / 2 * 2).txt", reason: .overCount, owner: "Draft \(index)")
        } + [OmittedFile(name: "last.txt", reason: .overCount, owner: "Draft")]
        var detail: String = ""
        let time: Duration = ContinuousClock().measure {
            detail =
                BackupText.exportBanner(for: FakeBackupStore.contents(omittedFiles: files), locale: locale)?.detail ?? ""
        }
        XCTAssertTrue(detail.hasPrefix("Over 10,000 files: 0.txt (Draft 0), 0.txt (Draft 1), 2.txt (Draft 2)"))
        XCTAssertTrue(detail.hasSuffix(", last.txt"))
        // Looking through the whole list for each name would take far longer.
        XCTAssertLessThan(time, .seconds(3))
    }

    /// The banner after an import or a recovery, for one message, for several, and without a backup.
    func testLossBanner() {
        /// The banner's title and detail.
        func text(_ losses: BackupLosses, hasBackup: Bool = true) -> [String]? {
            BackupText.lossBanner(for: losses, hasBackup: hasBackup, locale: locale).map { [$0.title, $0.detail] }
        }
        XCTAssertNil(text(BackupLosses()))
        XCTAssertEqual(
            text(BackupLosses(outgoingMessages: 1)),
            ["1 unsent message could not be restored", "Its file is missing from the backup."])
        XCTAssertEqual(
            text(BackupLosses(outgoingMessages: 2)),
            ["2 unsent messages could not be restored", "Their files are missing from the backup."])
        XCTAssertEqual(text(BackupLosses(outgoingMessages: 1), hasBackup: false)?.last, "Its file is missing.")
        XCTAssertEqual(
            text(BackupLosses(templateFiles: 1)), ["1 attachment could not be restored", "Its file is missing from the backup."])
        XCTAssertEqual(
            text(BackupLosses(draftAttachments: 1, outgoingMessages: 1, templateFiles: 1)),
            ["1 unsent message and 2 attachments could not be restored", "Their files are missing from the backup."])
    }

    /// The banner after a recovery that could not name an account, alone and with lost files.
    func testLostAccountBanner() {
        let one: UnknownAccounts = UnknownAccounts(accounts: 1, rules: 3, snoozes: 2, inviteAnswers: 1)
        let cases: [(BackupLosses, UnknownAccounts, [String])] = [
            (BackupLosses(), one, ["1 account could not be restored", "Add it again. 3 rules and 2 snoozes are lost."]),
            (
                BackupLosses(outgoingMessages: 1), one,
                [
                    "1 account and 1 unsent message could not be restored",
                    "Add the account again. 3 rules and 2 snoozes are lost.",
                ]
            ),
            (
                BackupLosses(draftAttachments: 2, outgoingMessages: 1), UnknownAccounts(accounts: 2, snoozes: 1),
                ["2 accounts, 1 unsent message and 2 attachments could not be restored", "Add the accounts again. 1 snooze is lost."]
            ),
            (
                BackupLosses(), UnknownAccounts(accounts: 2, rules: 1),
                ["2 accounts could not be restored", "Add them again. 1 rule is lost."]
            ),
            (
                BackupLosses(), UnknownAccounts(accounts: 1, signatures: 1),
                ["1 account could not be restored", "Add it again. 1 signature is lost."]
            ),
            (
                BackupLosses(), UnknownAccounts(accounts: 1, signatures: 1, aliases: 2, rules: 3),
                ["1 account could not be restored", "Add it again. 3 rules, 1 signature and 2 sender addresses are lost."]
            ),
            (BackupLosses(), UnknownAccounts(accounts: 1), ["1 account could not be restored", "Add it again."]),
        ]
        for (losses, accounts, expected) in cases {
            for hasBackup in [true, false] {
                let banner: BannerContent? = BackupText.lossBanner(
                    for: losses, accounts: accounts, hasBackup: hasBackup, locale: locale)
                XCTAssertEqual(banner.map { [$0.title, $0.detail] }, expected)
            }
        }
    }

    /// An export is named after its day.
    func testExportFileName() throws {
        let utc: TimeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(
            BackupText.exportFileName(on: Date(timeIntervalSince1970: 1_798_156_800), timeZone: utc),
            "Rimu backup 2026-12-25.rimubackup")
    }

    /// The save panel names the private mail a backup holds and what it leaves out.
    func testExportNote() {
        XCTAssertEqual(
            BackupText.exportNote,
            "Not encrypted. Includes drafts and unsent mail, but no passwords or downloaded mail.")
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
        XCTAssertEqual(damaged.actionTitle(), "Restore")
        XCTAssertEqual(
            StartProblem.damaged(backup: nil).detail(),
            "The file is damaged. Mail downloads again from the server. Rules, templates, signatures and drafts are "
                + "restored if they can be read.")
        XCTAssertEqual(StartProblem.newerVersion.title, "Database from a newer Rimu")
        XCTAssertEqual(StartProblem.newerVersion.detail(), "Update Rimu to open it.")
        XCTAssertEqual(StartProblem.diskFull.title, "Not enough disk space")
        XCTAssertEqual(StartProblem.diskFull.detail(), "Rimu needs about 200 MB to start.")
        XCTAssertEqual(StartProblem.diskFull.actionTitle(), "Try Again")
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
