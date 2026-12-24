import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Mail waiting in the Outbox when the app quits. Over the fake service: nothing is sent.
@MainActor
final class QuitSendingTests: XCTestCase {
    /// A model over a fake with accounts 1 and 2 and secrets for both.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "One")
        service.addAccount(id: 2, email: "two@example.com", displayName: "Two")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(60),
            deliverySleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// How many calls of a method the fake recorded.
    ///
    /// - Parameters:
    ///   - name: The method.
    ///   - service: The fake.
    /// - Returns: The count.
    private func calls(_ name: String, _ service: FakeMailService) -> Int {
        service.calls.filter { $0 == name }.count
    }

    /// A message still in its undo-send delay goes out before the app quits.
    func testQuitSendsAMessageInItsUndoDelay() async throws {
        let (service, model) = await makeApp()
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Hi")
        _ = await draft.send()
        XCTAssertTrue(service.deliverCalls.isEmpty)

        let finished: Bool = await model.prepareForQuit(timeout: .seconds(3))

        XCTAssertTrue(finished)
        XCTAssertEqual(calls("sendNow", service), 1, "due at once, not after the delay")
        XCTAssertEqual(service.deliverCalls, [1], "only the account with waiting mail")
        XCTAssertTrue(try service.waitingOutbox().isEmpty)
    }

    /// With nothing waiting, or only failed mail, a quit sends nothing.
    func testQuitLeavesFailedMailAlone() async throws {
        let (service, model) = await makeApp()
        service.addOutboxEntry(id: 5, accountID: 1, subject: "Refused", to: [], status: .failed, error: "No such user")

        _ = await model.prepareForQuit(timeout: .seconds(3))

        XCTAssertTrue(service.deliverCalls.isEmpty)
        XCTAssertEqual(try service.waitingOutbox().map(\.id), [5])
    }

    /// Mail scheduled with Send Later keeps its time.
    func testQuitLeavesScheduledMailAlone() async throws {
        let (service, model) = await makeApp()
        let id: Int64 = try service.sendScheduled(
            draft: DraftInfo(
                accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Later", markdown: "",
                inReplyTo: nil, attachments: []),
            savedDraftId: nil, sendAt: Int64(Date().timeIntervalSince1970) + 3600)

        _ = await model.prepareForQuit(timeout: .seconds(3))

        XCTAssertTrue(service.deliverCalls.isEmpty)
        XCTAssertEqual(calls("sendNow", service), 0)
        XCTAssertEqual(try service.waitingOutbox().map(\.id), [id])
    }

    /// A server that cannot be reached holds the quit only for the bound;
    /// the message stays queued for the next launch.
    func testQuitGivesUpWhenTheServerCannotBeReached() async throws {
        let (service, model) = await makeApp()
        service.addOutboxEntry(id: 5, accountID: 1, subject: "Waiting", to: [])
        service.holdDelivery(for: 1)
        let start: Date = Date()

        _ = await model.prepareForQuit(timeout: .seconds(3), sendTimeout: .milliseconds(200))

        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(try service.waitingOutbox().map(\.status), [.queued])
        service.releaseDelivery(for: 1)
    }

    /// A message being handed over is waited for beyond the bound.
    func testQuitWaitsForAMessageBeingHandedOver() async throws {
        let (service, model) = await makeApp()
        service.addOutboxEntry(id: 5, accountID: 1, subject: "Large", to: [])
        service.holdDelivery(for: 1)
        var hasQuit: Bool = false
        let quit: Task<Void, Never> = Task {
            _ = await model.prepareForQuit(timeout: .seconds(3), sendTimeout: .milliseconds(200))
            hasQuit = true
        }
        for _ in 0..<400 where service.runningDeliveries(of: 1) == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        service.markOutgoing(5, as: .sending)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(hasQuit, "the transfer is not broken off")

        service.markOutgoing(5, as: .queued)
        service.releaseDelivery(for: 1)
        await quit.value

        XCTAssertTrue(try service.waitingOutbox().isEmpty, "it went out")
    }

    /// What was typed in a quick reply just before the quit is saved.
    func testQuitSavesAQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Almost lost")

        _ = await model.prepareForQuit(timeout: .seconds(3))

        let id: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertTrue(try XCTUnwrap(service.savedDraft(id)).markdown.contains("Almost lost"))
    }
}
