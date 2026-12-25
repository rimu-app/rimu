import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The Activity window's entry points and what feeds its log.
@MainActor
final class ActivityWiringTests: XCTestCase {
    /// A model with one syncable account, an inbox of two messages and a folder.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Invoices", kind: .folder)
        service.addMessages([1, 2], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// Wait until a condition holds (the fake's syncs run on other threads).
    ///
    /// - Parameter condition: The condition.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Exporting writes the text; a file that cannot be written says so.
    func testExportReportsAFailedWrite() async throws {
        let (_, model) = await makeApp()
        let folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file: URL = folder.appendingPathComponent("log.txt")
        let saved: Bool = await model.saveActivityText("LOG", to: file)
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "LOG")
        XCTAssertNil(model.notice)
        let failed: Bool = await model.saveActivityText("LOG", to: folder.appendingPathComponent("missing/log.txt"))
        XCTAssertFalse(failed)
        XCTAssertEqual(model.notice?.hasPrefix("Could not save the log: "), true)
    }

    /// A sent message that cannot be copied to Sent is logged once, although
    /// every round names it, and another one is logged also when the first is
    /// copied meanwhile and the number stays the same.
    func testAnUnreadableSentCopyIsLoggedOnce() async {
        let (_, model) = await makeApp()
        let rounds: [(unreadable: [Int64], logged: Int)] = [
            ([], 0), ([7], 1), ([7], 1), ([9], 2), ([9], 2), ([9, 10, 11], 3), ([], 3), ([9, 10], 3),
        ]
        for (unreadable, expected) in rounds {
            var summary: SyncSummary = SyncSummary(
                sent: 0, sendFailures: 0, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0)
            summary.sentCopiesUnreadable = unreadable
            await model.logSync(
                SyncReport(accountID: 1, accountName: "Work", outcome: .synced(summary), duration: .seconds(1), isLarge: false))
            XCTAssertEqual(
                model.activity.entries.filter { $0.text.hasPrefix("Couldn't save") }.count, expected, "\(unreadable)")
        }
        let logged: [ActivityEntry] = model.activity.entries.filter { $0.text.hasPrefix("Couldn't save") }
        XCTAssertEqual(
            Set(logged.map(\.text)), ["Couldn't save 1 sent message to Sent", "Couldn't save 2 sent messages to Sent"])
        XCTAssertTrue(logged.allSatisfy { $0.status == .error && $0.accountID == 1 })
    }

    /// Copies that moves left behind are logged once for each folder, by the
    /// name the sidebar shows, also when the round changed nothing else.
    func testCopiesLeftByMovesAreLogged() async {
        let (_, model) = await makeApp()
        var summary: SyncSummary = SyncSummary(
            sent: 0, sendFailures: 0, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0)
        for copies: [Int64] in [[], [11], [10, 11, 10, 99]] {
            summary.copiesLeft = copies
            await model.logSync(
                SyncReport(accountID: 1, accountName: "Work", outcome: .synced(summary), duration: .seconds(1), isLarge: false))
        }
        XCTAssertEqual(
            model.activity.entries.map(\.text).sorted(),
            ["Left 2 copies in Inbox", "Left a copy in Invoices", "Left a copy in Invoices"])
    }

    /// ⌥⌘0 is a menu key equivalent, so it works from any window.
    func testShortcut() {
        XCTAssertEqual(MailCommand.showActivity.menuShortcut, KeyboardShortcut("0", modifiers: [.option, .command]))
        XCTAssertEqual(MailCommand.showActivity.shortcutLabel, "⌥⌘0")
        XCTAssertEqual(MailCommand.showActivity.title, "Show Activity")
        XCTAssertEqual(MailCommand.showActivity.icon, .refresh)
        XCTAssertEqual(MailCommand.showActivity.menuTitle, "Show Activity", "the key shows as a key equivalent")
    }

    /// The palette lists "Show Activity" with its keycap; running it asks for the window.
    func testPaletteAndCommandOpenTheWindow() async {
        let (_, model) = await makeApp()
        let entry: PaletteEntry? = model.paletteEntries().first { $0.action == .command(.showActivity) }
        XCTAssertEqual(entry?.title, "Show Activity")
        XCTAssertEqual(entry?.icon, .refresh)
        XCTAssertEqual(entry?.shortcut, "⌥⌘0")
        XCTAssertNil(entry?.disabledReason)
        XCTAssertTrue(model.canPerform(.showActivity))
        XCTAssertEqual(model.activityWindowRequest, 0)
        await model.perform(.showActivity)
        XCTAssertEqual(model.activityWindowRequest, 1)
        model.openPalette()
        if let entry {
            await model.startPaletteEntry(entry).value
        }
        XCTAssertEqual(model.activityWindowRequest, 2)
        XCTAssertFalse(model.palette.isOpen)
    }

    /// A sync round logs what it did, with the time it took.
    func testSyncRoundIsLogged() async {
        let (service, model) = await makeApp()
        service.setSyncSummary(
            SyncSummary(sent: 1, sendFailures: 0, newMessages: 2, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 1)
        await model.syncNow()
        XCTAssertEqual(model.activity.entries.map(\.text), ["Synced", "Sent 1 message"])
        XCTAssertEqual(model.activity.entries.first?.result?.hasPrefix("2 new · "), true)
        XCTAssertEqual(model.activity.entries.first?.accountName, "Work")
        XCTAssertEqual(model.activity.entries.first?.result?.hasPrefix("2 new · "), true)
        XCTAssertTrue(model.sync.syncingAccounts.isEmpty)
    }

    /// A refused sign-in is logged as a fixable error with the server's message.
    func testSyncFailureIsLogged() async {
        let (service, model) = await makeApp()
        service.failSync(with: RimuError.Login(message: "invalid_grant: Token has been expired"), for: 1)
        await model.syncNow()
        let entry: ActivityEntry? = model.activity.entries.first
        XCTAssertEqual(entry?.text, "Sign-in failed")
        XCTAssertEqual(entry?.status, .error)
        XCTAssertEqual(entry?.detail, ActivityErrorDetail(message: "invalid_grant: Token has been expired", fixable: true))
        XCTAssertEqual(model.activity.errorCount, 1)
    }

    /// Live events: new inbox mail, a dropped connection and a refused sign-in.
    func testCoreEventsAreLogged() async {
        let (_, model) = await makeApp()
        await model.handle(.mailChanged(accountId: 1, newMessages: 3))
        await model.handle(.mailChanged(accountId: 1, newMessages: 0))
        await model.handle(.pushDisconnected(accountId: 1, error: "connection reset", retryIn: 5))
        await model.handle(.pushLoginFailed(accountId: 1, error: "AUTHENTICATIONFAILED"))
        XCTAssertEqual(
            model.activity.entries.map(\.text), ["Sign-in failed", "Offline, will retry", "New mail in Inbox"])
        XCTAssertEqual(model.activity.entries.last?.result, "3 messages")
        XCTAssertEqual(model.activity.entries.first?.detail?.fixable, true)
    }

    /// A quiet round logs nothing; a round that brought mail logs "Synced".
    func testQuietRoundIsNotLogged() async {
        let (service, model) = await makeApp()
        await model.syncNow()
        XCTAssertTrue(model.activity.entries.isEmpty)
        service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 2, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 1)
        await model.syncNow()
        XCTAssertEqual(model.activity.entries.map(\.text), ["Synced"])
    }

    /// An unreachable server is named by its host, looked up off the main
    /// thread once per account; without a host the old wording stays.
    func testUnreachableHost() async {
        let (service, model) = await makeApp()
        service.failSync(with: RimuError.Network(message: "timed out"), for: 1)
        await model.syncNow()
        XCTAssertEqual(model.activity.entries.first?.text, "Offline, will retry", "no servers configured")

        let (hosted, hostedModel) = await makeApp()
        hosted.setAccountServers(
            ServerInfo(imapHost: "imap.example.com", imapPort: 993, smtpHost: "smtp.example.com", smtpPort: 465), for: 1)
        hosted.failSync(with: RimuError.Network(message: "timed out"), for: 1)
        let before: Int = hosted.mainThreadCalls
        await hostedModel.syncNow()
        XCTAssertEqual(hostedModel.activity.entries.first?.text, "Couldn't reach imap.example.com")
        XCTAssertEqual(hostedModel.activity.entries.first?.detail?.host, "imap.example.com")
        await hostedModel.handle(.pushDisconnected(accountId: 1, error: "reset", retryIn: 5))
        XCTAssertEqual(hostedModel.activity.entries.first?.detail?.message, "reset")
        XCTAssertEqual(hostedModel.activity.entries.first?.text, "Couldn't reach imap.example.com")
        XCTAssertEqual(hosted.calls.filter { $0 == "accountServers" }.count, 1, "cached per account")
        XCTAssertEqual(hosted.mainThreadCalls, before)
        _ = service
    }

    /// Archive is logged with the account of its mailbox.
    func testArchiveIsLogged() async {
        let (_, model) = await makeApp()
        await model.open(1)
        await model.perform(.archive)
        let entry: ActivityEntry? = model.activity.entries.first
        XCTAssertEqual(entry?.text, "Archived 1 conversation")
        XCTAssertEqual(entry?.accountID, 1)
        XCTAssertTrue(entry?.result.map { $0.hasSuffix(" s") } ?? true, "a duration, or nothing when under 0.05 s")
    }

    /// The footer's statistics are read off the main thread.
    func testStorageStats() async {
        let (service, model) = await makeApp()
        service.setStorageStats(StorageStats(messages: 1_204_388, unindexed: 0, bytes: 6_200_000_000))
        let before: Int = service.mainThreadCalls
        await model.refreshStorageStats()
        XCTAssertEqual(model.activity.storage?.messages, 1_204_388)
        XCTAssertEqual(service.mainThreadCalls, before)
        service.setStorageStats(StorageStats(messages: 5, unindexed: 0, bytes: 1))
        await model.sampleActivity(wasSyncing: true)
        XCTAssertEqual(model.activity.storage?.messages, 5, "read again after a round")
        XCTAssertNil(model.activity.indexing)
    }

    /// During a sync a sample reads only the message counts: the size on
    /// disk, which walks the data directory, is not measured again.
    func testSampleDuringSyncDoesNotMeasureDisk() async {
        let (service, model) = await makeApp()
        service.setStorageStats(StorageStats(messages: 10, unindexed: 0, bytes: 77))
        await model.refreshStorageStats()
        service.holdSync(for: 1)
        let round: Task<Void, Never> = Task { await model.syncNow() }
        await waitUntil { service.runningSyncs(of: 1) == 1 }
        let walks: Int = service.calls.filter { $0 == "storageStats" }.count
        let before: Int = service.mainThreadCalls
        service.setStorageStats(StorageStats(messages: 12, unindexed: 2, bytes: 99))
        await model.sampleActivity(wasSyncing: true)
        XCTAssertEqual(service.calls.filter { $0 == "storageStats" }.count, walks)
        XCTAssertEqual(service.mainThreadCalls, before)
        XCTAssertEqual(model.activity.indexing?.remaining, 2)
        XCTAssertEqual(model.activity.storage, StorageStats(messages: 12, unindexed: 2, bytes: 77), "the size is kept")
        service.releaseSync(for: 1)
        await round.value
    }

    /// The RUNNING section lists downloads from sync progress; accounts give their dot colour.
    func testOperationsAndAccountIndex() async {
        let (_, model) = await makeApp()
        XCTAssertTrue(model.activityOperations.isEmpty)
        if let account = model.sidebar.accounts.first {
            model.sync.progress.started(account, isFirst: true)
        }
        model.sync.progress.record(accountID: 1, mailbox: "INBOX", done: 2, total: 10)
        XCTAssertEqual(
            model.activityOperations, [ActivityOperation(accountID: 1, accountName: "Work", task: .downloading, done: 2, total: 10)])
        XCTAssertEqual(model.accountIndex(1), 0)
        XCTAssertNil(model.accountIndex(99))
        XCTAssertNil(model.accountIndex(nil))
    }
}
