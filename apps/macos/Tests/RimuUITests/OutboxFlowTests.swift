import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The Outbox in the app: the sidebar row and count, the list selection,
/// Retry / Edit / Cancel, the keys, and the status line.
@MainActor
final class OutboxFlowTests: XCTestCase {
    /// A model over a fake with account 1 (inbox 10) and three waiting
    /// messages: 30 queued (newest), 31 failed, 32 queued (oldest).
    ///
    /// - Returns: The fake and the model, the Outbox read.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 12, accountID: 1, name: "Drafts", kind: .drafts)
        service.addMessages([1, 2], to: 10)
        let anna: Person = Person(name: "Anna Petrova", email: "anna@example.com")
        service.addOutboxEntry(id: 32, accountID: 1, subject: "Old", to: [anna], queuedAt: 1_700_000_000)
        service.addOutboxEntry(
            id: 31, accountID: 1, subject: "Refused", to: [Person(name: "Tomás Ruiz", email: "t@x")], status: .failed,
            error: "Code: 550, Enhanced code: 5.1.1, Message: Mailbox unavailable", attempts: 3, queuedAt: 1_700_000_100,
            lastAttempt: 1_700_000_200)
        service.addOutboxEntry(id: 30, accountID: 1, subject: "New", to: [anna], queuedAt: 1_700_000_300, attachments: ["a.pdf"])
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.outbox.refresh()
        return (service, model)
    }

    /// The row and its count show while messages wait; names are read for the rows.
    func testSidebarRowAndList() async {
        let (_, model) = await makeApp()
        XCTAssertTrue(model.showsOutboxRow)
        XCTAssertEqual(model.outbox.waitingCount, 3)
        XCTAssertEqual(model.outbox.entries.map(\.id), [30, 31, 32], "newest first")
        XCTAssertEqual(model.outbox.summaries[30]?.attachments.count, 1)
        await model.select(.outbox)
        XCTAssertEqual(model.list.source, .outbox)
        XCTAssertEqual(model.toolbarTitle, "Outbox")
        XCTAssertEqual(model.mailboxTabIcon, .outbox)
        await model.perform(.next)
        XCTAssertEqual(model.outbox.selectedID, 30, "j selects the first message")
        await model.perform(.next)
        XCTAssertEqual(model.outbox.selectedID, 31)
        await model.perform(.previous)
        XCTAssertEqual(model.outbox.selectedID, 30)
    }

    /// Retry makes it due and delivers its account at once.
    func testRetry() async {
        let (service, model) = await makeApp()
        await model.retryOutgoing(31)
        await model.delivery.waitUntilIdle()
        XCTAssertTrue(service.calls.contains("retrySend"))
        XCTAssertEqual(service.deliverCalls, [1])
    }

    /// Edit takes it out of the queue into compose.
    func testEdit() async {
        let (_, model) = await makeApp()
        await model.editOutgoing(31)
        XCTAssertEqual(model.compose.models.values.first?.draft.subject, "Refused")
        XCTAssertFalse(model.outbox.entries.contains { $0.id == 31 })
    }

    /// Cancel moves it to Drafts with an undo that sends it again.
    func testCancelAndUndo() async throws {
        let (service, model) = await makeApp()
        await model.select(.outbox)
        model.outbox.select(31)
        await model.cancelOutgoing(31)
        XCTAssertFalse(model.outbox.entries.contains { $0.id == 31 })
        XCTAssertEqual(model.outbox.selectedID, 32, "the selection moves to the next row")
        XCTAssertEqual(try service.drafts().map(\.subject), ["Refused"])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Drafts")
        await model.undoFromBar()
        XCTAssertEqual(service.sentDrafts.last?.subject, "Refused")
        XCTAssertTrue(model.outbox.entries.contains { $0.subject == "Refused" })
        XCTAssertNil(model.undo.offer, "no new undo-send offer")
    }

    /// `#` cancels the selected message; archive does nothing in the Outbox.
    func testKeys() async throws {
        let (service, model) = await makeApp()
        await model.select(.outbox)
        model.outbox.select(30)
        await model.perform(.archive)
        XCTAssertTrue(model.outbox.entries.contains { $0.id == 30 })
        XCTAssertFalse(service.calls.contains("archiveThread"))
        await model.perform(.trash)
        XCTAssertFalse(model.outbox.entries.contains { $0.id == 30 })
        XCTAssertEqual(try service.drafts().map(\.subject), ["New"])
        await model.perform(.openInNewTab)
        XCTAssertNil(model.tabs.active)
    }

    /// `#` is given for message 30, and message 31 selected, or the Inbox
    /// shown, before its task begins or after it has ended: message 30 goes
    /// to Drafts and the others stay queued as they are.
    func testCancelTakesBackTheMessageItWasGivenFor() async throws {
        for (showsInbox, endsFirst) in [(false, false), (false, true), (true, false), (true, true)] {
            let name: String = "the Inbox shown: \(showsInbox), Cancel ends first: \(endsFirst)"
            let (service, model) = await makeApp()
            await model.select(.outbox)
            model.outbox.select(30)
            let others: [OutboxEntry] = model.outbox.entries.filter { $0.id != 30 }
            let started: Task<Void, Never> = model.start(.trash)
            if endsFirst {
                await started.value
            }
            if showsInbox {
                await model.selectMailbox(10)
            } else {
                model.outbox.select(31)
            }
            await started.value

            XCTAssertEqual(try service.waitingOutbox(), others, name)
            XCTAssertEqual(try service.drafts().map(\.subject), ["New"], name)
            XCTAssertEqual(model.outbox.selectedID, 31, name)
        }
    }

    /// Cancel is asked for twice at once: there is one draft and no
    /// failure, and Undo queues the message again.
    func testCancellingTwiceAtOnceIsNoFailure() async throws {
        let (service, model) = await makeApp()
        async let first: Void = model.cancelOutgoing(30)
        async let second: Void = model.cancelOutgoing(30)
        _ = await (first, second)

        XCTAssertNil(model.notice)
        XCTAssertEqual(try service.drafts().map(\.subject), ["New"])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Drafts")
        await model.undoFromBar()
        XCTAssertEqual(model.outbox.entries.filter { $0.subject == "New" }.count, 1)
        XCTAssertEqual(try service.drafts().count, 0)
    }

    /// `#` is given for message 30, which has left the Outbox or is being
    /// sent by the time its task begins: the message selected next stays.
    func testCancelOfAMessageThatLeftSparesTheNextOne() async throws {
        for isSending in [false, true] {
            let name: String = "is being sent: \(isSending)"
            let (service, model) = await makeApp()
            await model.select(.outbox)
            model.outbox.select(30)
            let others: [OutboxEntry] = model.outbox.entries.filter { $0.id != 30 }
            let started: Task<Void, Never> = model.start(.trash)
            service.markOutgoing(30, as: isSending ? .sending : .sent)
            model.outbox.apply(try service.waitingOutbox())
            if isSending {
                model.outbox.select(31)
            }
            XCTAssertEqual(model.outbox.selectedID, 31, name)
            await started.value

            XCTAssertEqual(try service.waitingOutbox().filter { $0.id != 30 }, others, name)
            XCTAssertEqual(try service.drafts().count, 0, name)
        }
    }

    /// A message being sent counts as sending, cannot be taken back, and stays.
    func testAMessageBeingSentCannotBeTakenBack() async throws {
        let (service, model) = await makeApp()
        service.addOutboxEntry(
            id: 33, accountID: 1, subject: "In flight", to: [Person(name: nil, email: "b@x")], status: .sending,
            queuedAt: 1_700_000_400)
        await model.outbox.refresh()
        XCTAssertEqual(model.outbox.waitingCount, 4)
        XCTAssertEqual(model.outbox.sendingCount, 3, "two queued and the one being sent")
        XCTAssertEqual(model.outbox.failedEntries.map(\.id), [31])
        let entry: OutboxEntry = try XCTUnwrap(model.outbox.entries.first { $0.id == 33 })
        XCTAssertEqual(model.outboxPhase(entry), .sending)

        await model.editOutgoing(33)
        XCTAssertTrue(model.compose.models.isEmpty, "no compose window")
        XCTAssertEqual(model.notice, "Could not take the message back: the message is already being sent")
        await model.cancelOutgoing(33)
        XCTAssertNil(model.undo.offer)
        XCTAssertTrue(try service.drafts().isEmpty, "no draft is left behind")
        XCTAssertTrue(model.outbox.entries.contains { $0.id == 33 })
    }

    /// When everything is sent the row stays while selected, then goes.
    func testRowDisappears() async {
        let (service, model) = await makeApp()
        await model.select(.outbox)
        for id: Int64 in [30, 31, 32] {
            _ = try? service.outgoingToDraft(outboxId: id)
        }
        await model.outbox.refresh()
        XCTAssertEqual(model.outbox.waitingCount, 0)
        XCTAssertTrue(model.showsOutboxRow, "kept while it is the selected mailbox")
        await model.select(.smart(.allInboxes))
        XCTAssertFalse(model.showsOutboxRow)
    }

    /// The phase of a row follows the pass state and the connection.
    func testPhasesInTheApp() async {
        let (service, model) = await makeApp()
        let queued: OutboxEntry? = model.outbox.entries.first { $0.id == 30 }
        XCTAssertEqual(queued.map { model.outboxPhase($0) }, .queued)
        service.failSync(with: RimuError.Network(message: "down"), for: 1)
        await model.syncNow()
        XCTAssertTrue(model.isOffline)
        XCTAssertEqual(queued.map { model.outboxPhase($0) }, .waiting(attempts: 0))
        XCTAssertEqual(model.statusLineText, "Offline · 3 waiting to send")
    }
}
