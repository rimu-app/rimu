import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// First-sync and catch-up progress: the banner state, the status line, the
/// throttled live fill of the list, search during a sync, pausing on a
/// network error, and no notifications for imported mail.
@MainActor
final class SyncProgressTests: XCTestCase {
    /// A test account.
    private let account: AccountInfo = AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: "Work", signature: "", canSync: true, auth: .password, usesLabels: false, addresses: [])

    // MARK: State machine

    /// A first sync: indeterminate, then counts, then gone.
    func testFirstSyncBanner() {
        let progress: SyncProgress = SyncProgress()
        progress.started(account, isFirst: true)
        XCTAssertEqual(progress.banner?.accountName, "Work")
        XCTAssertNil(progress.banner?.fraction, "indeterminate before the first event")
        XCTAssertTrue(progress.isIncomplete)

        progress.record(accountID: 1, mailbox: "INBOX", done: 18_204, total: 212_880)
        XCTAssertEqual(progress.banner?.done, 18_204)
        XCTAssertEqual(progress.banner?.mailbox, "INBOX")
        XCTAssertEqual(progress.banner?.fraction ?? 0, 18_204.0 / 212_880.0, accuracy: 0.0001)

        progress.record(accountID: 1, mailbox: "INBOX", done: 100, total: 212_880)
        XCTAssertEqual(progress.banner?.done, 18_204, "counts never go backwards")

        progress.finished(1, failure: nil)
        XCTAssertNil(progress.banner)
        XCTAssertFalse(progress.isIncomplete)
    }

    /// Routine syncs stay quiet; more than 200 remaining shows the banner.
    func testLargeThreshold() {
        let quiet: SyncProgress = SyncProgress()
        quiet.started(account, isFirst: false)
        XCTAssertNil(quiet.banner)
        quiet.record(accountID: 1, mailbox: "INBOX", done: 1_000, total: 1_150)
        XCTAssertNil(quiet.banner, "150 remaining is routine")
        quiet.record(accountID: 1, mailbox: "INBOX", done: 1_000, total: 5_000)
        XCTAssertNil(quiet.banner, "decided at the first event of the sync")

        let large: SyncProgress = SyncProgress()
        large.started(account, isFirst: false)
        large.record(accountID: 1, mailbox: "INBOX", done: 1_000, total: 1_201)
        XCTAssertNotNil(large.banner, "201 remaining is large")
    }

    /// A network error part way pauses with the counts kept; the next sync resumes.
    func testPauseAndResume() {
        let progress: SyncProgress = SyncProgress()
        progress.started(account, isFirst: true)
        progress.record(accountID: 1, mailbox: "INBOX", done: 500, total: 2_000)
        progress.finished(1, failure: .offline)
        XCTAssertEqual(progress.banner?.phase, .paused)
        XCTAssertEqual(progress.banner?.done, 500)
        XCTAssertTrue(progress.hasPaused)

        progress.started(account, isFirst: false)
        XCTAssertEqual(progress.banner?.phase, .running, "resumes with the counts kept")
        XCTAssertEqual(progress.banner?.done, 500)
        progress.record(accountID: 1, mailbox: "Archive", done: 2_000, total: 2_000)
        progress.finished(1, failure: nil)
        XCTAssertNil(progress.banner)

        progress.started(account, isFirst: true)
        progress.finished(1, failure: .signIn)
        XCTAssertNil(progress.banner, "other failures do not pause")
    }

    /// Counts use grouped digits; the status line shows them while syncing.
    func testFormattingAndStatusLine() {
        XCTAssertEqual(SyncProgress.format(212_880, locale: Locale(identifier: "en_US")), "212,880")
        XCTAssertEqual(SyncProgress.format(7, locale: Locale(identifier: "en_US")), "7")
        let progress: SyncProgress = SyncProgress()
        XCTAssertEqual(progress.statusText(for: .syncing), "Syncing…")
        progress.started(account, isFirst: false)
        progress.record(accountID: 1, mailbox: "INBOX", done: 18_204, total: 212_880)
        let text: String = progress.statusText(for: .syncing)
        XCTAssertEqual(text, "Syncing · \(SyncProgress.format(18_204)) / \(SyncProgress.format(212_880))")
        XCTAssertEqual(progress.statusText(for: .idle(lastSynced: nil)), "Not synced yet")
    }

    // MARK: With the app model

    /// One account with inbox 10 holding 1 and 2; password available; observer installed.
    ///
    /// - Parameters:
    ///   - interval: The progress refresh interval.
    ///   - poster: The notification poster.
    /// - Returns: The fake and the model.
    private func makeApp(
        interval: Duration = .milliseconds(300),
        poster: NotificationTests.FakePoster = NotificationTests.FakePoster()
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([2, 1], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            progressRefreshInterval: interval,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: poster,
                isAppActive: { false }, activateApp: {}, now: { NotificationTests.now })
        )
        await model.installObserver()
        await model.loadInitialState()
        return (service, model)
    }

    /// The list fills in during the sync without losing the selection; progress
    /// refreshes are throttled and the end always refreshes.
    func testLiveFillThrottledWithFinalRefresh() async {
        let (service, model) = await makeApp(interval: .milliseconds(300))
        await model.open(2)
        let steps: [FakeMailService.SyncStep] = (0..<10).map { index in
            FakeMailService.SyncStep(mailbox: "INBOX", done: UInt64(index + 1) * 50, total: 1_000, newMessages: [UInt64(100 + index)])
        }
        service.scriptSync(steps, for: 1, delay: 0.02)
        let before: Int = service.calls.filter { $0 == "smartConversations" }.count

        await model.syncNow()

        let refreshes: Int = service.calls.filter { $0 == "smartConversations" }.count - before
        XCTAssertGreaterThanOrEqual(refreshes, 2, "at least one live refresh and the final one")
        XCTAssertLessThanOrEqual(refreshes, 4, "ten events in ~0.2 s are throttled")
        XCTAssertEqual(model.list.rows.count, 12, "the final refresh shows everything")
        XCTAssertEqual(model.list.selectedID, 2, "the selection stays")
        XCTAssertNil(model.sync.progress.banner)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// Search runs while a sync is in progress, and says results may be incomplete.
    func testSearchDuringSync() async throws {
        let (service, model) = await makeApp()
        service.setSearchHits("x", [1])
        let steps: [FakeMailService.SyncStep] = (0..<20).map { index in
            FakeMailService.SyncStep(mailbox: "INBOX", done: UInt64(index + 1) * 50, total: 5_000)
        }
        service.scriptSync(steps, for: 1, delay: 0.05)
        let syncing: Task<Void, Never> = Task { await model.syncNow() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(model.sync.isSyncing)

        model.updateSearch("x")
        await model.searchTask?.value

        XCTAssertTrue(model.sync.isSyncing, "search finished while the sync still runs")
        XCTAssertEqual(model.list.rows.map(\.id), [1])
        XCTAssertTrue(model.sync.progress.isIncomplete, "the incomplete note shows")
        XCTAssertNotNil(model.sync.progress.banner, "4,950 remaining is large")
        await syncing.value
        XCTAssertFalse(model.sync.progress.isIncomplete)
    }

    /// A network error pauses the banner; the next sync continues and finishes.
    func testPausedThenResumed() async {
        let (service, model) = await makeApp()
        service.scriptSync([FakeMailService.SyncStep(mailbox: "INBOX", done: 300, total: 2_000)], for: 1)
        service.failSync(with: KitteError.Network(message: "reset"), for: 1)
        await model.syncNow()
        XCTAssertEqual(model.sync.progress.banner?.phase, .paused)
        XCTAssertEqual(model.sync.progress.banner?.done, 300)
        XCTAssertEqual(model.sync.status.text, "Offline, will retry")

        service.scriptSync([FakeMailService.SyncStep(mailbox: "INBOX", done: 2_000, total: 2_000)], for: 1)
        await model.syncNow()
        XCTAssertNil(model.sync.progress.banner)
    }

    /// A live connection coming back continues a paused sync at once.
    func testPushReconnectResumes() async throws {
        let (service, model) = await makeApp()
        service.scriptSync([FakeMailService.SyncStep(mailbox: "INBOX", done: 300, total: 2_000)], for: 1)
        service.failSync(with: KitteError.Network(message: "reset"), for: 1)
        await model.syncNow()
        let syncs: Int = service.calls.filter { $0 == "sync" }.count

        await model.handle(.pushDisconnected(accountId: 1, error: "reset", retryIn: 5))
        await model.handle(.mailChanged(accountId: 1, newMessages: 0))
        for _ in 0..<50 where service.calls.filter({ $0 == "sync" }).count == syncs {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(service.calls.filter { $0 == "sync" }.count, syncs + 1)
    }

    /// Imported mail never notifies; afterwards only mail arriving later does.
    func testNoNotificationsForTheImport() async {
        let poster: NotificationTests.FakePoster = NotificationTests.FakePoster()
        let (service, model) = await makeApp(poster: poster)
        let steps: [FakeMailService.SyncStep] = [
            FakeMailService.SyncStep(mailbox: "INBOX", done: 300, total: 600, newMessages: [30, 29, 28]),
            FakeMailService.SyncStep(mailbox: "INBOX", done: 600, total: 600, newMessages: [27, 26]),
        ]
        service.scriptSync(steps, for: 1)
        await model.syncNow()
        XCTAssertTrue(poster.posted.isEmpty)
        XCTAssertEqual(model.notificationSettings.lastNotified(1), 30, "the mark moves to the newest message")

        await model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(poster.posted.isEmpty, "nothing new yet")
        service.receive([40], in: 10)
        await model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(poster.posted.map(\.identifier), ["message-40"])
    }
}

/// The banner's wording, kept to two numbers.
final class FirstSyncBannerTextTests: XCTestCase {
    /// Downloaded and remaining counts with grouped digits; never negative.
    @MainActor
    func testCountsShowDownloadedAndRemaining() {
        let locale: Locale = Locale(identifier: "en_US")
        XCTAssertEqual(SyncProgress.format(18_204, locale: locale), "18,204")
        let text: String = FirstSyncBanner.counts(done: 50, total: 120)
        XCTAssertTrue(text.contains("50 downloaded"), text)
        XCTAssertTrue(text.contains("70 remaining"), text)
        XCTAssertTrue(FirstSyncBanner.counts(done: 130, total: 120).contains("0 remaining"))
    }
}
