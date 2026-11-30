import Foundation
import ShideCore
import SwiftUI
import XCTest

@testable import ShideUI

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
            await model.runPaletteEntry(entry)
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
        XCTAssertEqual(model.activity.entries.first?.accountName, "Work")
        XCTAssertEqual(model.activity.entries.first?.result?.hasPrefix("2 new · "), true)
        XCTAssertNil(model.sync.currentAccountID)
    }

    /// A refused sign-in is logged as a fixable error with the server's message.
    func testSyncFailureIsLogged() async {
        let (service, model) = await makeApp()
        service.failSync(with: ShideError.Login(message: "invalid_grant: Token has been expired"), for: 1)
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

    /// Archive is logged with the account of its mailbox.
    func testArchiveIsLogged() async {
        let (_, model) = await makeApp()
        await model.open(1)
        await model.perform(.archive)
        let entry: ActivityEntry? = model.activity.entries.first
        XCTAssertEqual(entry?.text, "Archived 1 conversation")
        XCTAssertEqual(entry?.accountID, 1)
        XCTAssertEqual(entry?.result?.hasSuffix(" s"), true)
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
