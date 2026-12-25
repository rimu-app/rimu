import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A sent reply or forward in its conversation (spec "Sent reply shown in
/// the thread at once"): the "Outgoing message" row right after Send, its
/// Undo, Retry and Open in Outbox, the delivered swap and the header count,
/// over the fake service (which never sends anything).
@MainActor
final class OutgoingFlowTests: XCTestCase {
    /// Send a quick reply to the open conversation and wait for its row.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - text: The reply's text.
    /// - Returns: The outbox id.
    private func sendQuickReply(_ model: AppModel, text: String = "Works for me.") async throws -> Int64 {
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText(text)
        await model.sendQuickReply()
        await model.queuedRefreshTask?.value
        return try XCTUnwrap(model.reader.outgoing.last?.id)
    }

    /// The ids of the expanded messages.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The ids.
    private func expanded(_ reader: ReaderModel) -> [UInt64] {
        reader.state.messages.filter(\.isExpanded).map(\.id)
    }

    /// Send: the row is there as soon as the send returns (before any
    /// delivery), the answered message stays expanded, the quick reply is
    /// back to Idle, and the header counts it.
    func testRowAppearsRightAfterSend() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let before: [UInt64] = expanded(model.reader)
        XCTAssertEqual(model.reader.messageCount, 3)

        let id: Int64 = try await sendQuickReply(model)

        XCTAssertEqual(model.reader.outgoing.map(\.id), [id])
        XCTAssertEqual(model.reader.outgoing.first?.preview, "Works for me.")
        XCTAssertEqual(expanded(model.reader), before, "the answered message stays expanded")
        XCTAssertEqual(model.reader.quickReply?.isOpen, false, "quick reply closes to Idle")
        XCTAssertEqual(model.reader.messageCount, 4, "3 messages + the outgoing one")
        XCTAssertEqual(ThreadHeader.countText(shown: model.reader.messageCount), " · 4 messages")
        XCTAssertTrue(service.deliverCalls.isEmpty, "nothing went to the network")
        let entry: OutboxEntry = try XCTUnwrap(model.reader.outgoing.first)
        XCTAssertEqual(model.outgoingStatus(entry, at: Date(timeIntervalSince1970: TimeInterval(entry.notBefore - 5))),
                       .undoWindow(secondsLeft: 5))
        XCTAssertEqual(model.outgoingSender(entry).isOwn, true)
    }

    /// "Undo" on the row is the undo bar's undo: the send is cancelled, the
    /// row and the bar go, and the quick reply reopens with the text.
    func testUndoFromTheRowReopensTheQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let id: Int64 = try await sendQuickReply(model)
        XCTAssertEqual(model.undo.offer?.label, "Sending…")

        await model.outgoingLink(.undo, for: id)

        XCTAssertFalse(try service.waitingOutbox().contains { $0.id == id })
        XCTAssertEqual(try service.drafts().count, 1)
        XCTAssertTrue(model.reader.outgoing.isEmpty, "the row is gone")
        XCTAssertNil(model.undo.offer, "the undo bar goes too")
        XCTAssertNil(model.undo.newest, "and its history entry")
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(quick.userText, "Works for me.")
        XCTAssertEqual(model.reader.messageCount, 3)
    }

    /// A send from a compose window comes back in its window on Undo.
    func testUndoFromTheRowReopensTheComposeWindow() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.reply(to: 1, all: false)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        let sent: Int64? = await compose.send()
        let id: Int64 = try XCTUnwrap(sent)
        await model.queuedRefreshTask?.value
        XCTAssertEqual(model.reader.outgoing.map(\.id), [id])

        await model.outgoingLink(.undo, for: id)

        XCTAssertFalse(try service.waitingOutbox().contains { $0.id == id })
        XCTAssertEqual(try service.drafts().count, 1)
        XCTAssertTrue(model.reader.outgoing.isEmpty)
        XCTAssertEqual(compose.phase, .editing)
        XCTAssertEqual(model.compose.pendingOpen, [compose.id], "its window opens again")
    }

    /// A forward names the forwarded message, from the quick reply and from a compose window.
    func testForwardsPassForwardOf() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.compose.typeAddress("anna@example.com,", in: .to)
        quick.setUserText("See below.")
        await model.sendQuickReply()
        XCTAssertEqual(service.sentDrafts.last?.forwardOf, 1)
        await model.queuedRefreshTask?.value
        XCTAssertEqual(model.reader.outgoing.count, 1, "the forward shows in the conversation")

        await model.forward(2)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.draft.subject == "Fwd: Subject 2" })
        compose.typeAddress("anna@example.com", in: .to)
        _ = await compose.send()
        XCTAssertEqual(service.sentDrafts.last?.forwardOf, 2)

        await model.reply(to: 3, all: false)
        let reply: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.draft.inReplyTo == 3 })
        _ = await reply.send()
        XCTAssertNil(service.sentDrafts.last?.forwardOf, "a reply is anchored by inReplyTo")
    }

    /// A failed message reads "Not sent"; Retry is the Outbox's retry.
    func testRetryFromTheRow() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addOutboxEntry(
            id: 7, accountID: 1, subject: "Re: Subject 1", to: [Person(name: nil, email: "anna@example.com")], status: .failed,
            error: "Code: 550, Message: Mailbox unavailable", attempts: 1, queuedAt: 1_700_000_100)
        service.setOutgoingThread(7, threadID: 100)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let entry: OutboxEntry = try XCTUnwrap(model.reader.outgoing.first)
        XCTAssertEqual(model.outgoingStatus(entry, at: Date()), .failed)
        XCTAssertEqual(model.reader.messageCount, 4)

        await model.outgoingLink(.retry, for: 7)

        XCTAssertTrue(service.calls.contains("retrySend"))
        let retried: OutboxEntry = try XCTUnwrap(model.reader.outgoing.first)
        XCTAssertEqual(retried.status, .queued, "the row shows the retried state")
    }

    /// "Open in Outbox" selects the Outbox with the message selected.
    func testOpenInOutboxSelectsTheMessage() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addOutboxEntry(
            id: 7, accountID: 1, subject: "Re: Subject 1", to: [Person(name: nil, email: "anna@example.com")], status: .failed,
            error: "Code: 550, Message: Mailbox unavailable", attempts: 1)
        service.addOutboxEntry(id: 8, accountID: 1, subject: "Other", to: [Person(name: nil, email: "b@example.com")])
        service.setOutgoingThread(7, threadID: 100)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)

        await model.outgoingLink(.openInOutbox, for: 7)

        XCTAssertEqual(model.sidebar.selection, .outbox)
        XCTAssertEqual(model.outbox.selectedID, 7)
    }

    /// Delivered: after the pass the row is gone and the message from you
    /// sits in its place as a collapsed row; nothing else moves.
    func testDeliveredReplacesTheRowWithACollapsedMessage() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addMailbox(id: 11, accountID: 1, name: "Sent", kind: .sent)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let id: Int64 = try await sendQuickReply(model)
        let before: [UInt64] = expanded(model.reader)
        let focused: UInt64? = model.reader.focusedID

        // The core sends it and files it in Sent, read, before the entry leaves.
        service.updateOutboxEntry(id) { $0.status = .sent }
        service.receive([4], in: 11, read: true, from: "me@example.com")
        service.setThread([4], threadId: 100)
        service.updateMessage(4) { $0.date = 1_800_000_000 }
        await model.delivered(1, outcome: .delivered(DeliverySummary(sent: 1, sendFailures: 0, actionsApplied: 0, actionsRejected: 0)),
                              duration: .zero)

        XCTAssertTrue(model.reader.outgoing.isEmpty, "the outgoing row is gone")
        let last: ThreadMessage = try XCTUnwrap(model.reader.state.messages.last)
        XCTAssertEqual(last.id, 4, "in the same place: the last row")
        XCTAssertFalse(last.isExpanded, "collapsed, not opened")
        XCTAssertEqual(expanded(model.reader), before, "expanded messages stay")
        XCTAssertEqual(model.reader.focusedID, focused, "the focus stays")
        XCTAssertEqual(model.reader.messageCount, 4)
    }

    /// Cancel from the Outbox takes the row away (the draft goes to Drafts).
    func testCancelInTheOutboxRemovesTheRow() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let id: Int64 = try await sendQuickReply(model)

        await model.cancelOutgoing(id)

        XCTAssertTrue(model.reader.outgoing.isEmpty)
        XCTAssertEqual(service.savedDraftCount, 1, "back in Drafts")
    }

    /// The undo offer of a send leaves the history (and the bar) when the
    /// row's Undo takes it; other offers stay.
    func testTakeSendRemovesOnlyThatSend() {
        let undo: UndoModel = UndoModel(window: .seconds(60))
        undo.present(UndoOffer(kind: .flag(.single(1), messageID: 1), label: "Starred"))
        undo.present(UndoOffer(kind: .send(outboxID: 5), label: "Sending…"))
        XCTAssertNil(undo.sendOffer(outboxID: 6))
        let offer: UndoOffer? = undo.sendOffer(outboxID: 5)
        XCTAssertEqual(offer?.kind, .send(outboxID: 5))
        offer.map(undo.take)
        XCTAssertNil(undo.offer)
        XCTAssertEqual(undo.newest?.label, "Starred")
        XCTAssertNil(undo.sendOffer(outboxID: 5))
    }
}
