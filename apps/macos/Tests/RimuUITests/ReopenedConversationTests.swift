import RimuCore
import XCTest

@testable import RimuUI

/// Which mailbox a conversation counts as opened from, and which row its
/// commands act on, when it is opened again, its mailbox becomes known
/// later or a refresh comes late (the follow-up in the review of the
/// thirty-fourth reply in docs/outgoing-signing-review.md).
@MainActor
final class ReopenedConversationTests: XCTestCase {
    /// The query every test searches for.
    private static let query: String = "in:all tomorrow"

    /// Search for one message and open the hit.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - place: Where to open it.
    ///   - service: The fake.
    ///   - model: The model.
    /// - Returns: The reader that shows it.
    private func openHit(
        _ id: UInt64, in place: OpeningPlace, of service: FakeMailService, _ model: AppModel
    ) async throws -> ReaderModel {
        service.setSearchHits(Self.query, [id])
        await model.applySearch(Self.query)
        return try await QuickReplyFixtures.open(id, in: place, of: model)
    }

    /// Refresh as a live update or a sync does.
    ///
    /// - Parameters:
    ///   - model: The model.
    ///   - afterSync: Whether as after a sync.
    private func refresh(_ model: AppModel, afterSync: Bool) async {
        await afterSync ? model.refreshAfterChange() : model.refreshLive()
    }

    /// Message 2 is opened as a search hit, or from Spotlight, while its
    /// move to the Inbox waits for the server. Once that is confirmed the
    /// conversation counts as opened from the Inbox: message 2 leaves it
    /// when it is thrown away later, and "Reply to the latest instead"
    /// asked for before keeps message 1.
    func testTheFirstConfirmedMailboxIsKeptWhereverTheHitIsOpen() async throws {
        let choices: [Bool] = [false, true]
        for (thrown, place, afterSync, fromSpotlight) in [Int64(20), 21].flatMap({ thrown in
            OpeningPlace.allCases.flatMap { place in
                choices.flatMap { sync in choices.map { (thrown, place, sync, $0) } }
            }
        }) where !fromSpotlight || place == .tab {
            let name: String = "mailbox \(thrown), \(place), after a sync: \(afterSync), from Spotlight: \(fromSpotlight)"
            let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
            service.setUnconfirmed([2])
            let reader: ReaderModel
            if fromSpotlight {
                await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 2))
                reader = model.activeReader
            } else {
                reader = try await openHit(2, in: place, of: service, model)
            }
            XCTAssertNil(reader.openedFrom, name)
            await model.openQuickReply(.reply, to: 1)
            let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
            quick.setUserText("For Anna")
            service.setUnconfirmed([])
            await refresh(model, afterSync: afterSync)
            XCTAssertEqual(reader.openedFrom, 10, name)
            XCTAssertEqual(model.actionRow?.mailboxId, 10, name)
            let held: HeldCall = HeldCall()
            service.replyDraftHook = { id in
                if id == 2 {
                    held.wait()
                }
            }
            let press: QuickReplyPress = quick.press
            let choosing: Task<Void, Never> = Task { @MainActor in await model.replyToLatestInstead(of: press) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.putFirst(2, in: thrown)
            await refresh(model, afterSync: afterSync)
            held.release()
            await choosing.value

            XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
            XCTAssertEqual(quick.targetID, 1, name)
            await model.sendQuickReply(quick.press)
            XCTAssertEqual(service.sentDrafts.map(\.to), [["sender1@example.com"]], name)
            XCTAssertEqual(service.sentDrafts.first?.markdown.contains("> quoted 1"), true, name)
        }
    }

    /// The hit's mailbox becomes known, and the hit is thrown away, while
    /// the conversation still loads: the first one counts.
    func testTheFirstConfirmedMailboxIsKeptWhileTheConversationLoads() async throws {
        for place in OpeningPlace.allCases {
            let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
            service.setUnconfirmed([2])
            let held: HeldCall = HeldCall()
            service.threadOutgoingHook = { held.wait() }
            let opening: Task<ReaderModel, Error> = Task { @MainActor in
                try await self.openHit(2, in: place, of: service, model)
            }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.threadOutgoingHook = nil
            service.setUnconfirmed([])
            await model.refreshLive()
            service.putFirst(2, in: 20)
            await model.refreshLive()
            held.release()
            let reader: ReaderModel = try await opening.value
            XCTAssertEqual(reader.openedFrom, 10, "\(place)")
            XCTAssertEqual(reader.state.messages.map(\.id), [1], "\(place)")
        }
    }
}
