import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Sync errors map to the right status line text.
@MainActor
final class SyncStatusTests: XCTestCase {
    /// An error that is not the core's.
    private struct OtherError: LocalizedError {
        /// The description shown.
        var errorDescription: String? { "boom" }
    }

    /// Every `RimuError` case maps to a failure group and text.
    func testErrorsMapToStatusText() {
        let cases: [(Error, SyncFailure, String)] = [
            (RimuError.Login(message: "x"), .signIn, "Sign-in failed"),
            (RimuError.Network(message: "x"), .offline, "Offline, will retry"),
            (RimuError.NotFound(message: "gone"), .other(message: "gone"), "Sync failed: gone"),
            (RimuError.Invalid(message: "bad"), .other(message: "bad"), "Sync failed: bad"),
            (RimuError.Storage(message: "disk"), .other(message: "disk"), "Sync failed: disk"),
            (OtherError(), .other(message: "boom"), "Sync failed: boom"),
        ]
        for (error, failure, text) in cases {
            XCTAssertEqual(SyncFailure.classify(error), failure, "\(error)")
            XCTAssertEqual(SyncStatus.failed(SyncFailure.classify(error)).text, text)
        }
    }

    /// Idle, syncing and missing-password states have their own text.
    func testOtherStatusText() {
        XCTAssertEqual(SyncStatus.idle(lastSynced: nil).text, "Not synced yet")
        XCTAssertTrue(SyncStatus.idle(lastSynced: Date()).text.hasPrefix("Up to date"))
        XCTAssertEqual(SyncStatus.syncing.text, "Syncing…")
        XCTAssertEqual(SyncFailure.missingSecret(email: "a@b").text, "No saved sign-in for a@b")
        XCTAssertTrue(SyncStatus.failed(.offline).isFailure)
        XCTAssertFalse(SyncStatus.syncing.isFailure)
    }

    /// "Retry" is offered by one offline row: the sync row first, else the
    /// live-update row; never for a sign-in problem or when all is well.
    func testRetryIsOfferedByOneOfflineRow() {
        let retrying: String = "Offline, retrying in 40 s"
        XCTAssertEqual(StatusLine.retryRow(status: .failed(.offline), separatePush: retrying, signInShown: false), .sync)
        XCTAssertEqual(StatusLine.retryRow(status: .failed(.offline), separatePush: nil, signInShown: false), .sync)
        XCTAssertEqual(StatusLine.retryRow(status: .idle(lastSynced: Date()), separatePush: retrying, signInShown: false), .push)
        XCTAssertEqual(StatusLine.retryRow(status: .syncing, separatePush: retrying, signInShown: false), .push)
        XCTAssertEqual(StatusLine.retryRow(status: .failed(.offline), separatePush: retrying, signInShown: true), .push)
        XCTAssertEqual(
            StatusLine.retryRow(status: .syncing, separatePush: PushCoordinator.connectingText, signInShown: false), .push,
            "an attempt under way can be started over")
        XCTAssertNil(StatusLine.retryRow(status: .idle(lastSynced: Date()), separatePush: nil, signInShown: false))
        XCTAssertNil(StatusLine.retryRow(status: .failed(.signIn), separatePush: nil, signInShown: false))
        XCTAssertNil(
            StatusLine.retryRow(
                status: .idle(lastSynced: nil), separatePush: PushCoordinator.signInFailedText, signInShown: false))
    }

    /// With several accounts in trouble the row says what happens now: an
    /// attempt under way before a wait, a refused sign-in before both.
    func testConnectingComesBeforeAWait() {
        let push: PushCoordinator = PushCoordinator(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" })
        )
        push.record(.pushDisconnected(accountId: 1, error: "reset", retryIn: 40))
        push.record(.pushDisconnected(accountId: 2, error: "reset", retryIn: 5))
        push.record(.pushConnecting(accountId: 2))
        XCTAssertEqual(push.statusText, "Connecting…")
        push.record(.pushLoginFailed(accountId: 2, error: "refused"))
        XCTAssertEqual(push.statusText, "Sign-in failed")
    }

    /// "Receive Mail" asks every running live connection to check now, and
    /// none when nothing runs.
    func testCheckNowAsksEveryRunningLiveConnection() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addAccount(id: 2, email: "work@example.com")
        let push: PushCoordinator = PushCoordinator(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" })
        )

        await push.checkNow()
        XCTAssertTrue(service.refreshedPushes.isEmpty)

        for account in try service.accounts() {
            await push.start(account)
        }
        push.record(.pushDisconnected(accountId: 2, error: "timeout", retryIn: 300))
        XCTAssertEqual(push.statusText, "Offline, retrying in 300 s")
        let setUpCalls: Int = service.mainThreadCalls
        await push.checkNow()

        XCTAssertEqual(service.refreshedPushes, [1, 2])
        XCTAssertEqual(service.mainThreadCalls, setUpCalls, "the check stays off the main thread")
    }

    /// A network error from the core becomes "Offline, will retry".
    func testCoordinatorReportsOffline() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.failSync(with: RimuError.Network(message: "timeout"), for: 1)
        let coordinator: SyncCoordinator = SyncCoordinator(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" })
        )

        let ran: Bool = await coordinator.syncAll(accounts: try! service.accounts())

        XCTAssertTrue(ran)
        XCTAssertEqual(coordinator.status.text, "Offline, will retry")
        XCTAssertFalse(coordinator.isSyncing)
    }

    /// Without a password the account is not synced and the status says so.
    func testCoordinatorReportsMissingPassword() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        let empty: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-\(UUID().uuidString)")
        let coordinator: SyncCoordinator = SyncCoordinator(
            service: service,
            secrets: SecretStore(dataDirectory: empty, keychain: { _, _ in nil })
        )

        await coordinator.syncAll(accounts: try! service.accounts())

        XCTAssertEqual(coordinator.status, .failed(.missingSecret(email: "me@example.com")))
        XCTAssertFalse(service.calls.contains("sync"))
    }

    /// Success records the time; accounts without a server are skipped.
    func testCoordinatorSuccessAndSkipsUnsyncable() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addAccount(id: 2, email: "local@example.com", canSync: false)
        let coordinator: SyncCoordinator = SyncCoordinator(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" })
        )

        await coordinator.syncAll(accounts: try! service.accounts())

        guard case .idle(let last) = coordinator.status else {
            return XCTFail("expected idle, got \(coordinator.status)")
        }
        XCTAssertNotNil(last)
        XCTAssertEqual(Set(service.syncPasswords.keys), [1])
    }
}

/// The status area never says the same thing twice.
final class StatusLineTextTests: XCTestCase {
    /// A live-update problem that repeats the sync row is folded into it.
    @MainActor
    func testDuplicateStatusIsShownOnce() {
        XCTAssertNil(StatusLine.separatePushStatus(push: "Sign-in failed", sync: "Sign-in failed", signInShown: false))
        XCTAssertNil(StatusLine.separatePushStatus(push: nil, sync: "Up to date", signInShown: false))
        XCTAssertEqual(StatusLine.separatePushStatus(push: "Offline, retrying in 5 s", sync: "Up to date · 10:00", signInShown: false), "Offline, retrying in 5 s")
    }

    /// One-line rows have a line icon for every state and no coloured dot:
    /// a check when up to date, refresh for any progress, cloud-off offline.
    @MainActor
    func testOneLineRowIcons() {
        XCTAssertEqual(StatusLine.icon(for: .idle(lastSynced: Date())), .check)
        XCTAssertEqual(StatusLine.icon(for: .idle(lastSynced: nil)), .refresh, "not synced yet: the first round is about to run")
        XCTAssertEqual(StatusLine.icon(for: .syncing), .refresh)
        XCTAssertEqual(StatusLine.icon(for: .failed(.offline)), .cloudOff)
        XCTAssertEqual(StatusLine.icon(for: .failed(.signIn)), .alert)
        XCTAssertEqual(StatusLine.icon(for: .failed(.missingSecret(email: "me@example.com"))), .alert)
        XCTAssertEqual(StatusLine.icon(for: .failed(.other(message: "disk full"))), .alert)
        XCTAssertEqual(StatusLine.pushIcon(for: "Offline, retrying in 5 s"), .cloudOff)
        XCTAssertEqual(StatusLine.pushIcon(for: PushCoordinator.connectingText), .cloudOff)
        XCTAssertEqual(StatusLine.pushIcon(for: PushCoordinator.signInFailedText), .alert)
        XCTAssertEqual(StatusLine.statusIconSize, 14)
    }
}
