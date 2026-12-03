import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// A sleep the test ends by hand: each call waits until `advance()`;
/// cancelling the waiting task ends it with `CancellationError`.
final class ManualSleeper: @unchecked Sendable {
    /// Guards `waiting`.
    private let lock: NSLock = NSLock()
    /// The pending sleeps: their duration and how to end them.
    private var waiting: [UUID: (duration: Duration, resume: (Bool) -> Void)] = [:]

    /// The durations of the sleeps waiting now.
    var pending: [Duration] {
        lock.withLock { waiting.values.map(\.duration) }
    }

    /// Sleep until `advance()` or cancellation.
    ///
    /// - Parameter duration: The requested duration (recorded only).
    /// - Throws: `CancellationError` when the task is cancelled.
    func sleep(_ duration: Duration) async throws {
        let id: UUID = UUID()
        let finished: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let resume: (Bool) -> Void = { continuation.resume(returning: $0) }
                let cancelledAlready: Bool = lock.withLock {
                    if Task.isCancelled {
                        return true
                    }
                    waiting[id] = (duration, resume)
                    return false
                }
                if cancelledAlready {
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            let resume: ((Bool) -> Void)? = lock.withLock { waiting.removeValue(forKey: id)?.resume }
            resume?(false)
        }
        if !finished {
            throw CancellationError()
        }
    }

    /// End every waiting sleep normally.
    func advance() {
        let resumes: [(Bool) -> Void] = lock.withLock {
            let all: [(Bool) -> Void] = waiting.values.map(\.resume)
            waiting.removeAll()
            return all
        }
        for resume in resumes {
            resume(true)
        }
    }
}

/// Delivering queued mail and actions without waiting for a sync round
/// (`deliver`), scheduled by `DeliveryCoordinator`.
@MainActor
final class DeliveryTests: XCTestCase {
    /// A model over a fake with accounts 1 and 2 (inboxes 10 and 20, messages
    /// 1…5 in 10), secrets for both, and a hand-driven delivery sleep.
    ///
    /// - Parameter sleeper: The delivery sleep.
    /// - Returns: The fake and the model.
    private func makeApp(_ sleeper: ManualSleeper) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "One")
        service.addAccount(id: 2, email: "two@example.com", displayName: "Two")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(60),
            deliverySleep: { try await sleeper.sleep($0) }
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// Wait until no delivery timer or pass is left to run.
    ///
    /// - Parameter model: The model.
    private func settle(_ model: AppModel) async {
        for _ in 0..<5 {
            await Task.yield()
        }
        await model.delivery.waitUntilIdle()
    }

    /// Wait until the sleeper has a pending sleep.
    ///
    /// - Parameter sleeper: The sleeper.
    private func waitForSleep(_ sleeper: ManualSleeper) async {
        for _ in 0..<200 where sleeper.pending.isEmpty {
            await Task.yield()
        }
    }

    /// Queue a message on account 1 through compose.
    ///
    /// - Parameter model: The model.
    private func sendOne(_ model: AppModel) async throws {
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Hi")
        _ = await draft.send()
    }

    /// A send delivers once its undo window has passed, not before.
    func testSendDeliversAfterTheWindow() async throws {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        try await sendOne(model)
        await waitForSleep(sleeper)
        XCTAssertTrue(service.deliverCalls.isEmpty, "nothing before the window")
        XCTAssertEqual(sleeper.pending, [DeliveryCoordinator.sendDelay])
        sleeper.advance()
        await settle(model)
        XCTAssertEqual(service.deliverCalls, [1])
        XCTAssertEqual(model.outbox.sendingCount, 0, "the outbox is read again")
        XCTAssertEqual(model.activity.entries.first?.text, "Sent 1 message")
    }

    /// A send cancelled within its window is not delivered.
    func testCancelledSendIsNotDelivered() async throws {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        try await sendOne(model)
        await waitForSleep(sleeper)
        await model.perform(.undo)
        sleeper.advance()
        await settle(model)
        XCTAssertTrue(service.deliverCalls.isEmpty)
    }

    /// Quick archives make one pass, after the last one's window.
    func testQuickActionsAreDebounced() async {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        await model.selectMailbox(10)
        await model.open(1)
        for _ in 0..<5 {
            await model.perform(.archive)
        }
        await waitForSleep(sleeper)
        XCTAssertEqual(sleeper.pending, [DeliveryCoordinator.actionDelay], "one timer, restarted by each action")
        XCTAssertTrue(service.deliverCalls.isEmpty)
        sleeper.advance()
        await settle(model)
        XCTAssertEqual(service.deliverCalls, [1])
    }

    /// A sync tick delivers for accounts mid-round, not for idle ones.
    func testTickDeliversForAccountsMidRound() async {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        service.holdSync(for: 1)
        let round: Task<Void, Never> = Task { _ = await model.sync.syncAll(accounts: model.sidebar.accounts.filter { $0.id == 1 }) }
        for _ in 0..<400 where service.runningSyncs(of: 1) == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        model.deliverForSyncingAccounts()
        await settle(model)
        XCTAssertEqual(service.deliverCalls, [1])
        service.releaseSync(for: 1)
        await round.value
    }

    /// Launch delivers once per account.
    func testLaunchDeliversOncePerAccount() async {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        model.deliverAll()
        await settle(model)
        XCTAssertEqual(service.deliverCalls.sorted(), [1, 2])
    }

    /// Never two passes of one account at once; a request meanwhile runs one follow-up.
    func testNoOverlappingPasses() async {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        service.holdDelivery(for: 1)
        model.delivery.deliver(1)
        for _ in 0..<400 where service.runningDeliveries(of: 1) == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        model.delivery.deliver(1)
        model.delivery.deliver(1)
        service.releaseDelivery(for: 1)
        await settle(model)
        XCTAssertEqual(service.deliverCalls, [1, 1], "the pass, then one follow-up")
        XCTAssertEqual(service.mostConcurrentDeliveries(of: 1), 1)
    }

    /// A pass that did nothing logs nothing; a failed pass logs the sync wording once.
    func testLogging() async {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        model.delivery.deliver(2)
        await settle(model)
        XCTAssertTrue(model.activity.entries.isEmpty)
        service.failDelivery(with: KitteError.Login(message: "bad"), for: 2)
        model.delivery.deliver(2)
        await settle(model)
        XCTAssertEqual(model.activity.entries.map(\.text), ["Sign-in failed"])
    }
}
