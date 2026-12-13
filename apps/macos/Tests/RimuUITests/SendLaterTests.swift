import XCTest

@testable import RimuCore
@testable import RimuUI

/// "Send Later": scheduling from the compose window, the bar and its undo, and the Outbox's wording.
@MainActor
final class SendLaterTests: XCTestCase {
    /// A fake with one account.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 12, accountID: 1, name: "Drafts", kind: .drafts)
        service.addMessages([1, 2], to: 10)
        return service
    }

    /// Build a model over a fake.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// An outbox entry.
    ///
    /// - Parameters:
    ///   - notBefore: Its due time.
    ///   - scheduled: Whether the user chose that time.
    ///   - status: Its state.
    /// - Returns: The entry.
    private func entry(notBefore: Int64, scheduled: Bool, status: OutboxStatus = .queued) -> OutboxEntry {
        OutboxEntry(
            id: 1, accountId: 1, fromAddress: "", subject: "S", recipients: ["a@x"], status: status, error: nil, attempts: 0,
            queuedAt: 100, notBefore: notBefore, lastAttempt: nil, preview: "", scheduled: scheduled)
    }

    /// Scheduling queues the message for its time with no undo-send window; Undo takes it back into a compose window.
    func testSchedulingQueuesTheMessageAndUndoReopensIt() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Later")
        let time: Date = Date(timeIntervalSince1970: 1_900_000_000)

        let outboxID: Int64? = await draft.send(at: time)
        await model.queuedRefreshTask?.value

        XCTAssertEqual(outboxID, 701)
        XCTAssertEqual(service.scheduledTimes, [1_900_000_000])
        XCTAssertFalse(service.calls.contains("send"), "not an ordinary send")
        XCTAssertEqual(draft.sentScheduledFor, time)
        XCTAssertEqual(model.undo.offer?.kind, .scheduledSend(outboxID: 701))
        XCTAssertEqual(model.undo.offer?.label, "Scheduled for \(LaterTimes.label(time))")
        XCTAssertEqual(model.undo.offer?.isSend, false, "Undo stays for the bar's usual time, not an undo-send window")
        XCTAssertTrue(model.outbox.entries.contains { $0.id == 701 && $0.scheduled })
        XCTAssertTrue(model.compose.models.isEmpty, "its window is gone")
        XCTAssertEqual(model.dueTimer.armedFor, Date(timeIntervalSince1970: 1_900_000_000.2))
        XCTAssertTrue(service.deliverCalls.isEmpty, "nothing is sent before its time")

        await model.perform(.undo)

        XCTAssertFalse(model.outbox.entries.contains { $0.id == 701 })
        XCTAssertEqual(model.compose.models.values.first?.draft.subject, "Later", "back in a compose window")
        XCTAssertNil(model.dueTimer.armedFor)
    }

    /// A message that fails validation is not scheduled.
    func testAnInvalidMessageIsNotScheduled() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        let outboxID: Int64? = await draft.send(at: Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertNil(outboxID)
        XCTAssertNotNil(draft.sendError)
        XCTAssertTrue(service.scheduledTimes.isEmpty)
    }

    /// "Send Now" makes a scheduled message due and starts a delivery pass.
    func testSendNow() async throws {
        let service: FakeMailService = makeService()
        let info: DraftInfo = DraftInfo(
            accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Later", markdown: "Hi",
            inReplyTo: nil, attachments: [])
        let id: Int64 = try service.sendScheduled(draft: info, savedDraftId: nil, sendAt: 1_900_000_000)
        let model: AppModel = await makeModel(service)
        await model.outbox.refresh()

        await model.sendOutgoingNow(id)
        await model.delivery.waitUntilIdle()

        XCTAssertTrue(service.calls.contains("sendNow"))
        XCTAssertEqual(service.deliverCalls, [1])
        XCTAssertFalse(model.outbox.entries.contains { $0.scheduled }, "no longer waiting for its time")
        XCTAssertNil(model.dueTimer.armedFor)
    }

    /// The Outbox's wording for a scheduled message, and what a time that has come turns it into.
    func testOutboxWording() {
        let due: Int64 = 1_900_000_000
        let when: Date = Date(timeIntervalSince1970: TimeInterval(due))
        let waiting: OutboxPhase = OutboxPresentation.phase(
            entry(notBefore: due, scheduled: true), now: due - 100, offline: false, passRunning: false, host: nil)
        XCTAssertEqual(waiting, .scheduled(until: due))
        XCTAssertEqual(OutboxPresentation.snippet(waiting), "Sends \(LaterTimes.label(when))")
        XCTAssertEqual(OutboxPresentation.tone(waiting), .secondary)
        let strip: SendStatusStripState = OutboxPresentation.strip(waiting)
        XCTAssertEqual(strip.kind, .scheduled)
        XCTAssertEqual(strip.text, "Sends \(LaterTimes.full(when)), only while Rimu is open")
        XCTAssertEqual(strip.links, [.sendNow, .edit, .cancel])
        XCTAssertEqual(strip.links.map(\.title), ["Send Now", "Edit", "Cancel"])
        XCTAssertTrue(RowMenu.outgoingHasMenu(waiting))

        XCTAssertEqual(
            OutboxPresentation.phase(
                entry(notBefore: due, scheduled: true), now: due - 100, offline: true, passRunning: false, host: nil),
            .scheduled(until: due), "offline or not, it says when it goes")
        XCTAssertEqual(
            OutboxPresentation.phase(
                entry(notBefore: due, scheduled: true), now: due + 1, offline: false, passRunning: false, host: nil),
            .queued, "its time has come: an ordinary waiting message")
        XCTAssertEqual(
            OutboxPresentation.phase(
                entry(notBefore: due, scheduled: false), now: due - 5, offline: false, passRunning: false, host: nil),
            .queued, "an undo-send window is not a schedule")
    }

    /// A scheduled reply inside its conversation reads "Sends …", not "Sending in N s".
    func testAScheduledReplyInItsConversation() {
        let due: Int64 = 1_900_000_000
        let scheduled: OutgoingRowStatus = OutgoingRowStatus.of(
            entry(notBefore: due, scheduled: true), now: TimeInterval(due - 86_400), offline: false, passRunning: false)
        XCTAssertEqual(scheduled, .scheduled(until: due))
        XCTAssertEqual(scheduled.text, "Sends \(LaterTimes.label(Date(timeIntervalSince1970: TimeInterval(due))))")
        XCTAssertEqual(scheduled.links, [])
        XCTAssertFalse(scheduled.counts)
        let window: OutgoingRowStatus = OutgoingRowStatus.of(
            entry(notBefore: due, scheduled: false), now: TimeInterval(due - 7), offline: false, passRunning: false)
        XCTAssertEqual(window, .undoWindow(secondsLeft: 7))
        XCTAssertEqual(window.text, "Sending in 7 s")
    }

    /// The bar of a scheduled send has a check and Undo, in the main window.
    func testTheBar() {
        let offer: UndoOffer = UndoOffer(kind: .scheduledSend(outboxID: 1), label: "Scheduled for Wed 08:00")
        XCTAssertEqual(UndoToastStyle(offer: offer).icon, .check)
        XCTAssertTrue(UndoToastStyle.offersUndo(offer))
        XCTAssertFalse(UndoToastStyle.showsInSettings(offer))
    }
}
