import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// Sync rounds run per account, concurrently: a long first download of one
/// account never holds back another account's rounds.
@MainActor
final class ConcurrentSyncTests: XCTestCase {
    /// A model over a fake with account 1 (inbox 10, message 1) and a secret for every account.
    ///
    /// - Returns: The fake and the model, initial state loaded.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "One")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero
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

    /// Add account 2 to the fake (inbox 20 and a folder 21) and read it into the sidebar.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The model.
    private func addSecondAccount(_ service: FakeMailService, _ model: AppModel) async {
        service.addAccount(id: 2, email: "two@example.com", displayName: "Two")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Projects", kind: .folder)
        service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 3, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 2)
        await model.sidebar.load()
    }

    /// While account 1's round is held open, account 2 syncs and finishes
    /// with all its completion work; account 1 is not started twice; its own
    /// completion runs when it ends.
    func testSecondAccountSyncsWhileTheFirstIsBusy() async {
        let (service, model) = await makeApp()
        service.holdSync(for: 1)
        let first: Task<Void, Never> = Task { await model.syncNow() }
        await waitUntil { service.runningSyncs(of: 1) == 1 }
        XCTAssertEqual(model.sync.syncingAccounts, [1])
        XCTAssertEqual(model.sync.status, .syncing)

        await addSecondAccount(service, model)
        await model.syncNow()

        XCTAssertEqual(model.sync.syncingAccounts, [1], "account 2 finished; account 1 still runs")
        XCTAssertTrue(model.sync.succeededAccounts.contains(2))
        XCTAssertNotNil(model.sync.lastSynced[2])
        XCTAssertTrue(model.activity.entries.contains { $0.accountID == 2 && $0.text == "Synced" })
        XCTAssertTrue(service.pushing.contains(2))
        XCTAssertEqual(model.sidebar.sections.first { $0.id == 2 }?.folders.map(\.name), ["Projects"])
        XCTAssertEqual(service.mostConcurrentSyncs(of: 1), 1, "account 1 was not started twice")
        XCTAssertEqual(model.sync.status, .syncing, "still syncing while account 1 runs")

        service.releaseSync(for: 1)
        await first.value
        XCTAssertTrue(model.sync.syncingAccounts.isEmpty)
        XCTAssertFalse(model.sync.isSyncing)
        XCTAssertTrue(model.sync.succeededAccounts.contains(1))
        XCTAssertTrue(service.pushing.contains(1))
        if case .idle(let last) = model.sync.status {
            XCTAssertNotNil(last)
        } else {
            XCTFail("idle once both finished, not \(model.sync.status)")
        }
    }

    /// Adding an account while another is downloading starts its first sync at once.
    func testAddingAnAccountWhileAnotherSyncs() async {
        let (service, model) = await makeApp()
        service.holdSync(for: 1)
        let first: Task<Void, Never> = Task { await model.syncNow() }
        await waitUntil { service.runningSyncs(of: 1) == 1 }
        await addSecondAccount(service, model)
        await model.accountAdded(2, fixed: false)
        XCTAssertTrue(model.sync.succeededAccounts.contains(2))
        XCTAssertEqual(model.firstSync?.isDone, true)
        XCTAssertTrue(model.activity.entries.contains { $0.accountID == 2 })
        service.releaseSync(for: 1)
        await first.value
    }

    /// A failed round of one account does not stop the other; the status
    /// shows the failure once every account is idle.
    func testFailureOfOneAccount() async {
        let (service, model) = await makeApp()
        await addSecondAccount(service, model)
        service.failSync(with: ShideError.Network(message: "down"), for: 1)
        let started: Bool = await model.sync.syncAll(accounts: model.sidebar.accounts)
        XCTAssertTrue(started)
        XCTAssertTrue(model.sync.succeededAccounts.contains(2))
        XCTAssertEqual(model.sync.failures[1], .offline)
        XCTAssertEqual(model.sync.status, .failed(.offline))
    }

    /// The aggregate status: syncing while any account runs; with all idle,
    /// a failure wins (in account order), else idle with the latest time.
    func testStatusAggregation() {
        let now: Date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            SyncCoordinator.aggregate(syncing: [2], failures: [1: .signIn], lastSynced: [:], order: [1, 2]), .syncing)
        XCTAssertEqual(
            SyncCoordinator.aggregate(syncing: [], failures: [2: .offline, 1: .signIn], lastSynced: [:], order: [1, 2]),
            .failed(.signIn))
        XCTAssertEqual(
            SyncCoordinator.aggregate(
                syncing: [], failures: [:], lastSynced: [1: now, 2: now.addingTimeInterval(60)], order: [1, 2]),
            .idle(lastSynced: now.addingTimeInterval(60)))
        XCTAssertEqual(SyncCoordinator.aggregate(syncing: [], failures: [:], lastSynced: [:], order: []), .idle(lastSynced: nil))
    }

    /// Nothing to start (every syncable account already mid-round): `syncAll` says so.
    func testNothingToStart() async {
        let (service, model) = await makeApp()
        service.holdSync(for: 1)
        let first: Task<Void, Never> = Task { await model.syncNow() }
        await waitUntil { service.runningSyncs(of: 1) == 1 }
        let started: Bool = await model.sync.syncAll(accounts: model.sidebar.accounts)
        XCTAssertFalse(started)
        service.releaseSync(for: 1)
        await first.value
    }

    /// The download banner prefers the account whose list is on screen, else the first.
    func testBannerPrefersTheShownAccount() {
        let progress: SyncProgress = SyncProgress()
        let one: AccountInfo = AccountInfo(
            id: 1, email: "one@example.com", username: "one@example.com", displayName: "One", signature: "", canSync: true,
            auth: .password, usesLabels: false, addresses: [])
        let two: AccountInfo = AccountInfo(
            id: 2, email: "two@example.com", username: "two@example.com", displayName: "Two", signature: "", canSync: true,
            auth: .password, usesLabels: false, addresses: [])
        progress.started(one, isFirst: true)
        progress.started(two, isFirst: true)
        XCTAssertEqual(progress.banner(preferring: nil)?.accountID, 1)
        XCTAssertEqual(progress.banner(preferring: 2)?.accountID, 2)
        XCTAssertEqual(progress.waitingNames(besides: 2), ["One"])
        XCTAssertEqual(progress.banner(preferring: 3)?.accountID, 1, "an account without a banner falls back to the first")
    }

    /// The download banner adds up every downloading account, so two
    /// accounts read as one total; it runs while any of them runs.
    func testBannerCombinesTheAccounts() {
        let progress: SyncProgress = SyncProgress()
        XCTAssertNil(progress.combinedBanner)
        let one: AccountInfo = AccountInfo(
            id: 1, email: "one@example.com", username: "one@example.com", displayName: "One", signature: "", canSync: true,
            auth: .password, usesLabels: false, addresses: [])
        let two: AccountInfo = AccountInfo(
            id: 2, email: "two@example.com", username: "two@example.com", displayName: "Two", signature: "", canSync: true,
            auth: .password, usesLabels: false, addresses: [])
        progress.started(one, isFirst: true)
        progress.started(two, isFirst: true)
        XCTAssertEqual(progress.combinedBanner, CombinedSyncProgress(phase: .running, done: nil, total: nil))
        XCTAssertNil(progress.combinedBanner?.fraction)

        progress.record(accountID: 1, mailbox: "INBOX", done: 63_360, total: 63_706)
        XCTAssertEqual(progress.combinedBanner?.total, 63_706, "an account without counts adds nothing yet")
        progress.record(accountID: 2, mailbox: "INBOX", done: 1_000, total: 21_026)
        let combined: CombinedSyncProgress? = progress.combinedBanner
        XCTAssertEqual(combined, CombinedSyncProgress(phase: .running, done: 64_360, total: 84_732))
        XCTAssertEqual(combined?.fraction ?? 0, 64_360.0 / 84_732.0, accuracy: 0.0001)
        XCTAssertEqual(
            FirstSyncBanner.counts(done: 64_360, total: 84_732).filter { $0.isNumber || $0 == " " || $0.isLetter },
            "64360 downloaded  20372 remaining")

        progress.finished(1, failure: .offline)
        XCTAssertEqual(progress.combinedBanner?.phase, .running, "the other account still downloads")
        progress.finished(2, failure: .offline)
        XCTAssertEqual(progress.combinedBanner?.phase, .paused)
        progress.finished(1, failure: nil)
        XCTAssertEqual(progress.combinedBanner, CombinedSyncProgress(phase: .paused, done: 1_000, total: 21_026))
        progress.finished(2, failure: nil)
        XCTAssertNil(progress.combinedBanner)
    }
}
