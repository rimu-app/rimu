import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Removing an account while its work runs: the removal waits for that work,
/// starts nothing new for the account, and keeps no failure, Activity entry
/// or notification of it; other accounts carry on.
@MainActor
final class AccountRemovalTests: XCTestCase {
    /// The fakes and the model of one run.
    struct Rig {
        /// The core.
        let service: FakeMailService
        /// The notification center.
        let poster: NotificationTests.FakePoster
        /// The model.
        let model: AppModel
    }

    /// Accounts 1 (inbox 10) and 2 (inbox 20), both notifying, and a model.
    ///
    /// - Returns: The rig, initial state loaded and all mail seen.
    private func makeRig() async -> Rig {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "One")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.addAccount(id: 2, email: "two@example.com", displayName: "Two")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([2], to: 20)
        let poster: NotificationTests.FakePoster = NotificationTests.FakePoster()
        let environment: AppEnvironment = AppEnvironment(
            preferences: MemoryPreferences(), dock: NotificationTests.FakeDock(), notifications: poster,
            isAppActive: { false }, activateApp: {}, now: { Date(timeIntervalSince1970: 1_700_000_000) })
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            environment: environment
        )
        await model.loadInitialState()
        await model.notifier.markAllSeen(accountID: 1)
        await model.notifier.markAllSeen(accountID: 2)
        return Rig(service: service, poster: poster, model: model)
    }

    /// Wait until a condition holds (the fake's calls run on other threads).
    ///
    /// - Parameter condition: The condition.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A round of the account that is removed mid-download is stopped and
    /// waited for; it leaves no failure, status or Activity entry. The other
    /// account's round runs on and is logged as usual.
    func testRemovingAnAccountDuringItsSyncWaitsForItAndLeavesNoTrace() async throws {
        let rig: Rig = await makeRig()
        rig.service.holdSync(for: 1)
        rig.service.holdSync(for: 2)
        let rounds: Task<Void, Never> = Task { await rig.model.syncNow() }
        await waitUntil { rig.service.runningSyncs(of: 1) == 1 && rig.service.runningSyncs(of: 2) == 1 }

        try await rig.model.removeAccount(1)
        XCTAssertEqual(rig.service.removedAccounts, [1])
        XCTAssertEqual(rig.service.runningSyncs(of: 1), 0, "the removal waited for the round")
        XCTAssertEqual(rig.model.sync.syncingAccounts, [2])
        XCTAssertNil(rig.model.sync.failures[1])
        XCTAssertFalse(rig.model.sync.signInFailedAccounts.contains(1))
        XCTAssertNil(rig.model.sync.progress.accounts[1])
        XCTAssertFalse(rig.model.activity.entries.contains { $0.accountID == 1 })

        rig.service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 1, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 2)
        rig.service.receive([3], in: 20)
        rig.service.releaseSync(for: 2)
        await rounds.value
        XCTAssertTrue(rig.model.sync.succeededAccounts.contains(2))
        XCTAssertTrue(rig.model.activity.entries.contains { $0.accountID == 2 && $0.text == "Synced" })
        XCTAssertEqual(rig.poster.posted.count, 1, "the other account still notifies")
        if case .idle = rig.model.sync.status {
        } else {
            XCTFail("idle, not \(rig.model.sync.status)")
        }
    }

    /// A delivery pass running when the removal starts is stopped and waited
    /// for, and its failure is neither logged nor shown as offline.
    func testRemovingAnAccountDuringItsDeliveryWaitsForIt() async throws {
        let rig: Rig = await makeRig()
        rig.service.holdDelivery(for: 1)
        rig.model.delivery.deliver(1)
        await waitUntil { rig.service.runningDeliveries(of: 1) == 1 }
        try await rig.model.removeAccount(1)
        XCTAssertEqual(rig.service.runningDeliveries(of: 1), 0)
        XCTAssertFalse(rig.model.delivery.running.contains(1))
        XCTAssertFalse(rig.model.delivery.offlineAccounts.contains(1))
        XCTAssertFalse(rig.model.activity.entries.contains { $0.accountID == 1 })
    }

    /// While the removal runs, nothing new starts for the account (a round,
    /// a delivery pass, a scheduled send, live updates) and its live events
    /// are dropped: no notification, no Activity entry, no live state.
    /// Asked twice, the account is removed once and both calls succeed.
    func testNothingStartsForAnAccountBeingRemoved() async throws {
        let rig: Rig = await makeRig()
        rig.service.holdRemoval()
        let first: Task<Void, Error> = Task { try await rig.model.removeAccount(1) }
        await waitUntil { rig.service.isRemoving(1) }
        let second: Task<Void, Error> = Task { try await rig.model.removeAccount(1) }

        _ = await rig.model.sync.syncAll(accounts: rig.model.sidebar.accounts)
        XCTAssertEqual(rig.service.mostConcurrentSyncs(of: 1), 0, "no round started")
        XCTAssertNil(rig.model.sync.failures[1])
        XCTAssertTrue(rig.model.sync.succeededAccounts.contains(2), "the other account syncs")
        rig.model.delivery.deliver(1)
        rig.model.delivery.schedule(.send(outboxID: 7, accountID: 1), after: .zero)
        await rig.model.delivery.waitUntilIdle()
        XCTAssertFalse(rig.service.deliverCalls.contains(1))
        if let one = rig.model.sidebar.accounts.first(where: { $0.id == 1 }) {
            await rig.model.push.start(one)
        }
        XCTAssertFalse(rig.model.push.running.contains(1))
        rig.service.receive([3], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        await rig.model.handle(.pushDisconnected(accountId: 1, error: "down", retryIn: 5))
        XCTAssertNil(rig.model.push.states[1])
        XCTAssertNil(rig.model.push.statusText)
        XCTAssertTrue(rig.poster.posted.isEmpty)

        rig.service.releaseRemoval()
        try await first.value
        try await second.value
        XCTAssertEqual(rig.service.removedAccounts, [1], "removed once")
        await rig.model.handle(.pushLoginFailed(accountId: 1, error: "late"))
        XCTAssertNil(rig.model.push.states[1], "a late event of the removed account is dropped")
        XCTAssertFalse(rig.model.activity.entries.contains { $0.accountID == 1 })
    }

    /// A failed removal leaves the account working: its rounds start again.
    func testAFailedRemovalLetsTheAccountSyncAgain() async {
        let rig: Rig = await makeRig()
        rig.service.failRemove(with: RimuError.Storage(message: "disk full"))
        let outcome: Bool = (try? await rig.model.removeAccount(1)) != nil
        XCTAssertFalse(outcome)
        XCTAssertTrue(rig.model.sidebar.accounts.contains { $0.id == 1 })
        rig.service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 2)
        await rig.model.syncNow()
        await waitUntil { rig.model.activity.entries.contains { $0.accountID == 2 } }
        XCTAssertTrue(rig.model.sync.succeededAccounts.contains(1))
        rig.model.delivery.deliver(1)
        await rig.model.delivery.waitUntilIdle()
        XCTAssertTrue(rig.service.deliverCalls.contains(1))
    }

    /// An account added after the account with the highest id was removed
    /// gets a new id (as the store issues them, migration 0036), so it takes
    /// over nothing kept for the removed one, such as its icon, its shape or its
    /// muted notifications. It syncs normally.
    func testAnAccountAddedAfterARemovalGetsANewIDAndNothingOfTheOld() async throws {
        let rig: Rig = await makeRig()
        AccountIconStore.shared.choose(.briefcase, for: 2)
        AccountIconStore.shared.choose(AccountShapeKind.ring, for: 2)
        rig.model.notificationSettings.setNotifies(false, for: 2)
        try await rig.model.removeAccount(2)

        let servers: ServerInfo = ServerInfo(
            imapHost: "imap.example.com", imapPort: 993, smtpHost: "smtp.example.com", smtpPort: 465)
        let id: Int64 = try rig.service.addAccount(
            email: "new@example.com", username: "", displayName: "New", servers: servers, auth: .password)
        XCTAssertEqual(id, 3, "not the removed account's 2")
        rig.service.addMailbox(id: 30, accountID: id, name: "INBOX", kind: .inbox)
        rig.service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 2, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: id)
        await rig.model.accountAdded(id, fixed: false)
        XCTAssertTrue(rig.model.sync.succeededAccounts.contains(id))
        XCTAssertTrue(rig.model.push.running.contains(id))
        XCTAssertNotEqual(AccountIconStore.shared.icon(for: id), .briefcase)
        XCTAssertNil(AccountIconStore.shared.shapes[id])
        XCTAssertTrue(rig.model.notificationSettings.notifies(id))
        XCTAssertFalse(rig.model.sidebar.accounts.contains { $0.id == 2 })
    }

    /// An Activity window filtered to the removed account goes back to all
    /// accounts, where it would otherwise show "All accounts" over the
    /// removed account's entries only.
    func testRemovingTheFilteredAccountClearsTheActivityFilter() async throws {
        let rig: Rig = await makeRig()
        rig.model.activity.accountFilter = 1
        try await rig.model.removeAccount(2)
        XCTAssertEqual(rig.model.activity.accountFilter, 1, "another account's filter stays")
        try await rig.model.removeAccount(1)
        XCTAssertNil(rig.model.activity.accountFilter)
    }

    /// A draft of the removed account that is open in a window becomes a new
    /// draft of the account left, and can be saved there.
    func testAnOpenDraftMovesToTheAccountLeft() async throws {
        let rig: Rig = await makeRig()
        rig.model.openCompose(ComposeDraft(accountID: 1), focus: .to)
        let draft: ComposeModel = try XCTUnwrap(rig.model.compose.models.values.first)
        draft.setMarkdown("Words")
        await draft.saveNow()
        let old: Int64 = try XCTUnwrap(draft.savedDraftID)

        try await rig.model.removeAccount(1)

        XCTAssertEqual(draft.draft.accountID, 2)
        XCTAssertEqual(draft.accounts.map(\.id), [2])
        XCTAssertFalse(draft.isDiscarded)
        XCTAssertTrue(draft.draft.markdown.contains("Words"))
        await draft.saveNow()
        XCTAssertNil(draft.saveError)
        let id: Int64 = try XCTUnwrap(draft.savedDraftID)
        XCTAssertNotEqual(id, old)
        XCTAssertEqual(rig.service.savedDraft(id)?.accountId, 2)
    }

    /// An untouched new message is not saved for having changed accounts,
    /// and with no account left its window closes.
    func testAnOpenDraftClosesWithTheLastAccount() async throws {
        let rig: Rig = await makeRig()
        rig.model.openCompose(ComposeDraft(accountID: 1), focus: .to)
        let draft: ComposeModel = try XCTUnwrap(rig.model.compose.models.values.first)
        try await rig.model.removeAccount(1)
        XCTAssertFalse(draft.shouldSave)
        try await rig.model.removeAccount(2)
        XCTAssertTrue(draft.isDiscarded, "the window closes")
        XCTAssertTrue(rig.model.compose.models.isEmpty)
    }

    /// A quick reply to the removed account's mail goes with it: nothing
    /// tries to save it for an account that is gone.
    func testAQuickReplyGoesWithItsAccount() async throws {
        let rig: Rig = await makeRig()
        await rig.model.selectMailbox(10)
        await rig.model.open(1)
        await rig.model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(rig.model.reader.quickReply)
        quick.setUserText("Words")
        try await rig.model.removeAccount(1)
        XCTAssertNil(rig.model.reader.quickReply)
        XCTAssertFalse(quick.compose.shouldSave)
        XCTAssertNil(quick.compose.saveError)
    }
}
