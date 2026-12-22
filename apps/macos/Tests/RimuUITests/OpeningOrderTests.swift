import RimuCore
import XCTest

@testable import RimuUI

/// Which of several openings, reads and refreshes of a conversation that is
/// open in a tab counts, when they end in another order than they were
/// asked for or one of them fails (the review of the thirty-ninth reply in
/// docs/outgoing-signing-review.md).
@MainActor
final class OpeningOrderTests: XCTestCase {
    /// Pick a message in Spotlight.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - model: The model.
    private func pick(_ id: UInt64, in model: AppModel) async {
        await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: id))
    }

    /// Answer the message a new reply goes to, and send it.
    ///
    /// - Parameters:
    ///   - sender: The message whose sender has to get it, with its quote.
    ///   - model: The model.
    ///   - service: The fake.
    ///   - name: What the failure names.
    private func assertReplyGoes(to sender: UInt64, from model: AppModel, _ service: FakeMailService, _ name: String) async throws {
        await model.openQuickReply(nil, in: model.quickReplyPlace())
        let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply, name)
        quick.setUserText("An answer")
        await model.sendQuickReply(quick.press)
        XCTAssertEqual(service.sentDrafts.map(\.to), [["sender\(sender)@example.com"]], name)
        XCTAssertEqual(service.sentDrafts.first?.markdown.contains("> quoted \(sender)"), true, name)
    }

    /// Message 2 is picked in Spotlight again, and while its row or its
    /// conversation is read, message 1 is picked, or chosen with `p`: the
    /// later choice counts, whichever is read first, and message 2 stays
    /// as that left it.
    func testAnEarlierPickLeavesALaterChoiceAlone() async throws {
        for (held, later) in [("row", "picked"), ("conversation", "picked"), ("conversation", "focused")] {
            for earlierEndsFirst in [false, true] {
                let name: String = "\(held) held, \(later), the earlier ends first: \(earlierEndsFirst)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                await pick(2, in: model)
                let reader: ReaderModel = model.activeReader
                service.updateMessage(2) { $0.isRead = false }
                await model.refreshLive()
                let hold: HeldCall = HeldCall()
                if held == "row" {
                    service.messageRowHook = { hold.wait() }
                } else {
                    service.threadMessagesHook = { hold.wait() }
                }
                let earlier: Task<Void, Never> = Task { @MainActor in await self.pick(2, in: model) }
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                service.messageRowHook = nil
                service.threadMessagesHook = nil
                if earlierEndsFirst {
                    hold.release()
                    await earlier.value
                }
                if later == "picked" {
                    await pick(1, in: model)
                } else {
                    _ = await reader.focus(by: -1)
                }
                hold.release()
                await earlier.value

                XCTAssertEqual(model.tabs.tabs.count, 1, name)
                XCTAssertEqual(
                    reader.state.messages.filter(\.isExpanded).map(\.id), later == "picked" ? [1] : [1, 2], name)
                XCTAssertEqual(reader.focusedID, 1, name)
                XCTAssertEqual(service.message(2)?.isRead, false, name)
                try await assertReplyGoes(to: 1, from: model, service, name)
            }
        }
    }

    /// Of two conversations picked in Spotlight one after the other, the
    /// later one is in front, also when the row of the first is read last.
    func testTheLaterPickIsInFront() async throws {
        let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
        service.addMessages([9], to: 10, read: true)
        await pick(9, in: model)
        await pick(1, in: model)
        let hold: HeldCall = HeldCall()
        service.messageRowHook = { hold.wait() }
        let earlier: Task<Void, Never> = Task { @MainActor in await self.pick(9, in: model) }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        service.messageRowHook = nil
        await pick(1, in: model)
        hold.release()
        await earlier.value

        XCTAssertEqual(model.activeReader.state.row?.id, 1)
    }
}
