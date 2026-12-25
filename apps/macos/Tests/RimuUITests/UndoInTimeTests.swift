import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Undo of something that can be taken back for a limited time only: the
/// core is asked at the click or key, however long an earlier command takes.
@MainActor
final class UndoInTimeTests: XCTestCase {
    /// What can be taken back for a limited time only.
    private enum Timed: String, CaseIterable {
        case send, scheduledSend, unsubscribeEmail, inviteAnswer, deletedForGood
    }

    /// How Undo is given.
    private enum Way: String, CaseIterable {
        /// The bar's button.
        case bar
        /// `z` with only a command from before under way.
        case key
        /// `z` with another command waiting for that one.
        case keyInLine
    }

    /// An account with 7, 8 and 9 in its Inbox (10), 31 and 32 in its Trash
    /// (12) and a delivery timer moved by hand.
    ///
    /// - Parameters:
    ///   - sleeper: The delivery timer's sleep.
    ///   - followUp: What a send's follow-up waits (`AppModel.sendSyncDelay`).
    /// - Returns: The fake and the model.
    private func makeApp(_ sleeper: ManualSleeper, followUp: Duration = .seconds(3600)) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Trash", kind: .trash)
        service.addMessages([7, 8, 9], to: 10, read: true)
        service.addMessages([31, 32], to: 12, read: true)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory, writer: { _, _, _ in }, remover: { _, _ in },
                keychain: { _, _ in "pw" }),
            searchDebounce: .zero, undo: UndoModel(window: .seconds(60)), sendSyncDelay: followUp,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}),
            deliverySleep: { try await sleeper.sleep($0) })
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(7)
        return (service, model)
    }

    /// Do something that can be taken back for a limited time.
    ///
    /// - Parameters:
    ///   - kind: What.
    ///   - service: The fake.
    ///   - model: The app.
    private func offer(_ kind: Timed, _ service: FakeMailService, _ model: AppModel) async throws {
        switch kind {
        case .send, .scheduledSend:
            await model.start(.compose).value
            let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            _ = model.compose.takePendingOpen()
            draft.setAddresses(.to, "anna@example.com")
            draft.setSubject("Hi")
            _ = await draft.send(at: kind == .send ? nil : Date(timeIntervalSince1970: 1_900_000_000))
            await model.queuedRefreshTask?.value
        case .unsubscribeEmail, .inviteAnswer:
            service.addOutboxEntry(id: 60, accountID: 1, subject: "Unsubscribe", to: [])
            model.undo.present(
                UndoOffer(
                    kind: kind == .inviteAnswer
                        ? .inviteAnswer(outboxID: 60, messageID: 7, previous: nil)
                        : .unsubscribeEmail(outboxID: 60, sender: "list@example.com"), label: "Sent", accountID: 1),
                lifetime: .seconds(60))
            model.delivery.schedule(.send(outboxID: 60, accountID: 1), after: .seconds(5))
        case .deletedForGood:
            let plan: DeletionPlanInfo = try service.planDeleteMessages(messages: [ListedMessage(mailboxId: 12, messageId: 31)])
            let batch: BatchInfo = try service.deleteForGood(plan: plan, undoSeconds: 5)
            model.undo.present(
                UndoOffer(
                    kind: .deletedForGood(batchID: try XCTUnwrap(batch.id), messageID: 31, accountIDs: [1]), label: "Deleted",
                    accountID: 1), lifetime: .seconds(60))
        }
    }

    /// Whether the core took it back.
    ///
    /// - Parameters:
    ///   - kind: What.
    ///   - service: The fake.
    /// - Returns: `true` when nothing leaves any more.
    private func isTakenBack(_ kind: Timed, _ service: FakeMailService) -> Bool {
        switch kind {
        case .send, .unsubscribeEmail:
            return service.calls.contains("cancelSend")
        case .scheduledSend:
            return service.calls.contains("outgoingToDraft")
        case .inviteAnswer:
            return service.calls.contains("undoInviteAnswer")
        case .deletedForGood:
            return service.ids(in: 12) == [31, 32]
        }
    }

    /// Every such Undo is asked of the core while an Archive given before it
    /// runs, and its timer stands still. What shows waits for the Archive; it
    /// comes also when a row is clicked meanwhile, which drops what waits.
    func testItIsAskedForAtOnce() async throws {
        for kind in Timed.allCases {
            for way in Way.allCases {
                for isClicked in [false, true] {
                    let name: String = "\(kind.rawValue), \(way.rawValue), clicked: \(isClicked)"
                    let sleeper: ManualSleeper = ManualSleeper()
                    let (service, model) = await makeApp(sleeper)
                    let hold: HeldCall = HeldCall()
                    service.archiveThreadHook = { hold.wait() }
                    var tasks: [Task<Void, Never>] = [model.start(.archive)]
                    if way == .keyInLine {
                        tasks.append(model.start(.next))
                    }
                    try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                    try await offer(kind, service, model)
                    XCTAssertFalse(isTakenBack(kind, service), name)

                    tasks.append(way == .bar ? model.startUndoFromBar() : model.start(.undo))
                    XCTAssertFalse(
                        model.delivery.pending.contains { if case .send = $0 { true } else { false } }, "timer: \(name)")
                    try await QuickReplyFixtures.waitUntil { isTakenBack(kind, service) }
                    XCTAssertTrue(isTakenBack(kind, service), name)
                    XCTAssertEqual(service.ids(in: 10), [7, 8, 9], "the Archive still runs: \(name)")
                    XCTAssertEqual(model.compose.takePendingOpen(), [], "nothing shows yet: \(name)")
                    if isClicked {
                        tasks.append(model.startClick(9, .activate))
                    }
                    hold.release()
                    for task in tasks {
                        await task.value
                    }
                    sleeper.advance()
                    XCTAssertEqual(service.ids(in: 10), [8, 9], name)
                    XCTAssertTrue(try service.outbox(accountId: 1).isEmpty, name)
                    XCTAssertEqual(
                        model.compose.takePendingOpen().count, kind == .send || kind == .scheduledSend ? 1 : 0,
                        "the draft opens: \(name)")
                    XCTAssertNil(model.commandOrder.running, name)
                    XCTAssertFalse(model.commandOrder.hasWaiting, name)
                }
            }
        }
    }

    /// `z` twice while an Archive runs: the first is about that, the second
    /// about the send before it, which does not go out meanwhile.
    func testTheSecondUndoIsAboutTheSend() async throws {
        let (service, model) = await makeApp(ManualSleeper())
        try await offer(.send, service, model)
        let hold: HeldCall = HeldCall()
        service.archiveThreadHook = { hold.wait() }
        var tasks: [Task<Void, Never>] = [model.start(.archive), model.start(.undo)]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        XCTAssertFalse(isTakenBack(.send, service), "the first one is about the Archive")
        tasks.append(model.start(.undo))
        try await QuickReplyFixtures.waitUntil { isTakenBack(.send, service) }
        XCTAssertTrue(isTakenBack(.send, service))
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        XCTAssertEqual(model.compose.takePendingOpen().count, 1)
        XCTAssertTrue(model.undo.history.entries.isEmpty)
    }

    /// The draft of a cancelled send is saved again at once: it is there also
    /// when the send's follow-up, which drops sent drafts, comes before the Archive ends.
    func testTheDraftIsSafeWhileItWaits() async throws {
        let (service, model) = await makeApp(ManualSleeper(), followUp: .milliseconds(60))
        let hold: HeldCall = HeldCall()
        service.archiveThreadHook = { hold.wait() }
        let moving: Task<Void, Never> = model.start(.archive)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        try await offer(.send, service, model)
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        await model.sendFollowUpTask?.value
        XCTAssertEqual(try service.drafts().map(\.subject), ["Hi"])
        hold.release()
        await moving.value
        await undoing.value
        XCTAssertEqual(model.compose.takePendingOpen().count, 1)
        XCTAssertNil(model.notice)
    }

    /// The core can not be asked: the message is still queued, and its timer runs again.
    func testAFailureLeavesTheTimer() async throws {
        let (service, model) = await makeApp(ManualSleeper())
        try await offer(.inviteAnswer, service, model)
        service.failInviteUndo(with: CocoaError(.fileReadUnknown))
        await model.startUndoFromBar().value
        XCTAssertEqual(model.delivery.pending, [.send(outboxID: 60, accountID: 1)])
        XCTAssertEqual(model.notice?.hasPrefix("Undo failed"), true)
    }
}
