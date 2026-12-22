import RimuCore
import XCTest

@testable import RimuUI

/// Which mailbox a conversation counts as opened from, and which row its
/// commands act on, when it is opened again, its mailbox becomes known
/// later or a refresh comes late (the follow-up in the review of the
/// thirty-fourth reply, and the review of the thirty-sixth, in
/// docs/outgoing-signing-review.md).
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
    /// asked for before keeps message 1. The same when it is confirmed
    /// during a refresh, after the list was read and before the row is.
    func testTheFirstConfirmedMailboxIsKeptWhereverTheHitIsOpen() async throws {
        let choices: [Bool] = [false, true]
        for (thrown, place, afterSync, fromSpotlight, duringRefresh) in [Int64(20), 21].flatMap({ thrown in
            OpeningPlace.allCases.flatMap { place in
                choices.flatMap { sync in choices.flatMap { spotlight in choices.map { (thrown, place, sync, spotlight, $0) } } }
            }
        }) where !fromSpotlight || place == .tab {
            let name: String =
                "mailbox \(thrown), \(place), after a sync: \(afterSync), from Spotlight: \(fromSpotlight), during a refresh: \(duringRefresh)"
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
            if duringRefresh {
                service.beforeMessageRowHook = { [weak service] in service?.setUnconfirmed([]) }
            } else {
                service.setUnconfirmed([])
            }
            await refresh(model, afterSync: afterSync)
            service.beforeMessageRowHook = nil
            XCTAssertEqual(reader.openedFrom, 10, name)
            // The list was read before the mailbox was known.
            XCTAssertEqual(model.actionRow?.mailboxId, duringRefresh && place == .pane ? nil : 10, name)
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

    /// A conversation is open from Junk, where its newest message 2 is, and
    /// is opened again from a hit for message 1 whose move to the Inbox
    /// waits for the server: it shows and answers what a new tab or window
    /// would, and a reply being written is kept.
    func testAHitWithoutAMailboxOpenedAgainShowsNothingOfJunk() async throws {
        for place in [OpeningPlace.tab, .window] {
            for (isWritten, isOpen) in [(false, false), (false, true), (true, true)] {
                let name: String = "\(place), written: \(isWritten), open before: \(isOpen)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                service.putFirst(2, in: 21)
                var quick: QuickReplyModel?
                if isOpen {
                    await model.selectMailbox(21)
                    let reader: ReaderModel = try await QuickReplyFixtures.open(2, in: place, of: model)
                    // The fake's row counts only the messages of its mailbox.
                    await model.refreshLive()
                    XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                    if isWritten {
                        await model.openQuickReply(.reply, to: 2)
                        quick = reader.quickReply
                        quick?.setUserText("For Anna")
                    }
                }
                service.setUnconfirmed([1])
                let reader: ReaderModel = try await openHit(1, in: place, of: service, model)

                XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
                XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1], name)
                XCTAssertEqual(reader.replyTargetID, 1, name)
                if isWritten {
                    XCTAssertTrue(reader.quickReply === quick, name)
                    XCTAssertEqual(quick?.compose.draft.info().to, ["sender2@example.com"], name)
                    XCTAssertEqual(quick?.compose.draft.markdown.contains("For Anna"), true, name)
                } else {
                    await model.openQuickReply(nil, in: model.quickReplyPlace())
                    XCTAssertEqual(reader.quickReply?.compose.draft.info().to, ["sender1@example.com"], name)
                    XCTAssertEqual(reader.quickReply?.compose.draft.markdown.contains("> quoted 1"), true, name)
                }
            }
        }
    }

    /// A conversation is open from the Inbox, and a hit for its message 2,
    /// whose move to Trash waits for the server, is opened there: it is shown.
    func testAHitWithoutAMailboxIsShownInTheTabOfItsConversation() async throws {
        for fromSpotlight in [false, true] {
            for place in [OpeningPlace.tab, .window] where !fromSpotlight || place == .tab {
                let name: String = "\(place), from Spotlight: \(fromSpotlight)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                service.putFirst(2, in: 20)
                await model.selectMailbox(10)
                let reader: ReaderModel = try await QuickReplyFixtures.open(1, in: place, of: model)
                XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
                service.setUnconfirmed([2])
                if fromSpotlight {
                    await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 2))
                } else {
                    _ = try await openHit(2, in: place, of: service, model)
                }
                XCTAssertEqual(model.conversationTabs.count, 1, name)
                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                XCTAssertEqual(reader.replyTargetID, 2, name)
            }
        }
    }

    /// A conversation is open from the Inbox with its newest message 2
    /// expanded, and a hit for its collapsed message 1 is opened there: it
    /// is expanded and a new reply answers it, as in a new tab or window. A
    /// reply being written is kept, and so is the mailbox it was opened from.
    func testAHitOpenedAgainIsTheOneAnswered() async throws {
        for (place, fromSpotlight) in [(OpeningPlace.tab, false), (.window, false), (.tab, true)] {
            for (isPending, isWritten, isOpen) in [
                (false, false, false), (false, false, true), (false, true, true),
                (true, false, false), (true, false, true), (true, true, true),
            ] {
                let name: String =
                    "\(place), from Spotlight: \(fromSpotlight), pending: \(isPending), written: \(isWritten), open before: \(isOpen)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                var quick: QuickReplyModel?
                if isOpen {
                    let reader: ReaderModel = try await QuickReplyFixtures.open(2, in: place, of: model)
                    XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [2], name)
                    if isWritten {
                        await model.openQuickReply(.reply, to: 2)
                        quick = reader.quickReply
                        quick?.setUserText("For Anna")
                    }
                }
                service.setUnconfirmed(isPending ? [1] : [])
                if fromSpotlight {
                    await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 1))
                } else {
                    _ = try await openHit(1, in: place, of: service, model)
                }
                let reader: ReaderModel = model.activeReader

                XCTAssertEqual(model.conversationTabs.count, 1, name)
                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1], name)
                XCTAssertEqual(reader.focusedID, 1, name)
                XCTAssertEqual(reader.openedFrom, isPending && !isOpen ? nil : 10, name)
                if isWritten {
                    XCTAssertTrue(reader.quickReply === quick, name)
                } else {
                    await model.openQuickReply(nil, in: model.quickReplyPlace())
                    reader.quickReply?.setUserText("For Ben")
                }
                await model.sendQuickReply(try XCTUnwrap(reader.quickReply, name).press)
                XCTAssertEqual(service.sentDrafts.map(\.to), [[isWritten ? "sender2@example.com" : "sender1@example.com"]], name)
                XCTAssertEqual(service.sentDrafts.first?.markdown.contains(isWritten ? "> quoted 2" : "> quoted 1"), true, name)
            }
        }
    }

    /// A conversation is open from the Inbox, its message 1 moves to Trash
    /// or Junk, and before the server confirms that the hit for it is opened
    /// there: it is shown and answered, as in a new tab or window, whether
    /// the conversation was refreshed before, after or not at all, and also
    /// when it was the message answered before.
    func testAHitOpenedAgainWhileItMovesIsShownAndAnswered() async throws {
        let places: [(OpeningPlace, Bool)] = [(.tab, false), (.window, false), (.tab, true)]
        for (thrown, (place, fromSpotlight)) in [Int64(20), 21].flatMap({ thrown in places.map { (thrown, $0) } }) {
            for (before, refreshes) in ["new", "collapsed", "answered"].flatMap({ before in
                ["before", "after", "no"].map { (before, $0) }
            }) {
                let name: String =
                    "mailbox \(thrown), \(place), from Spotlight: \(fromSpotlight), \(before), refresh: \(refreshes)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                switch before {
                case "collapsed":
                    _ = try await QuickReplyFixtures.open(2, in: place, of: model)
                case "answered":
                    _ = try await openHit(1, in: place, of: service, model)
                default:
                    break
                }
                service.putFirst(1, in: thrown)
                service.setUnconfirmed([1])
                if refreshes == "before" {
                    await model.refreshLive()
                }
                if fromSpotlight {
                    await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 1))
                } else {
                    _ = try await openHit(1, in: place, of: service, model)
                }
                if refreshes == "after" {
                    await model.refreshLive()
                }
                let reader: ReaderModel = model.activeReader

                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1], name)
                await model.openQuickReply(nil, in: model.quickReplyPlace())
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For Ben")
                await model.sendQuickReply(quick.press)
                XCTAssertEqual(service.sentDrafts.map(\.to), [["sender1@example.com"]], name)
                XCTAssertEqual(service.sentDrafts.first?.markdown.contains("> quoted 1"), true, name)
            }
        }
    }

    /// The conversation cannot be read, once or until the refresh, when the
    /// hit for its message 1, whose move waits for the server, is opened in
    /// its tab or window. After the refresh the hit is shown and answered,
    /// as in a new one; still in the Inbox, it counts as opened from there.
    func testAReadErrorWhileAMovingHitIsOpenedAgainIsMadeUpFor() async throws {
        let places: [(OpeningPlace, Bool)] = [(.tab, false), (.window, false), (.tab, true)]
        for (movedTo, (place, fromSpotlight)) in [Int64(20), 21, 10].flatMap({ to in places.map { (to, $0) } }) {
            for (before, failsOnce) in ["new", "collapsed", "answered"].flatMap({ [($0, true), ($0, false)] }) {
                let name: String =
                    "mailbox \(movedTo), \(place), from Spotlight: \(fromSpotlight), \(before), fails once: \(failsOnce)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                switch before {
                case "collapsed":
                    _ = try await QuickReplyFixtures.open(2, in: place, of: model)
                case "answered":
                    _ = try await openHit(1, in: place, of: service, model)
                default:
                    break
                }
                if movedTo != 10 {
                    service.putFirst(1, in: movedTo)
                }
                service.setUnconfirmed([1])
                service.threadMessagesHook = { [weak service] in
                    if failsOnce {
                        service?.threadMessagesHook = nil
                    }
                    throw RimuError.Storage(message: "disk I/O error")
                }
                if fromSpotlight {
                    await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 1))
                } else {
                    _ = try await openHit(1, in: place, of: service, model)
                }
                service.threadMessagesHook = nil
                await model.refreshLive()
                let reader: ReaderModel = model.activeReader

                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1], name)
                XCTAssertEqual(reader.openedFrom, movedTo == 10 && before != "new" ? 10 : nil, name)
                await model.openQuickReply(nil, in: model.quickReplyPlace())
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For Ben")
                await model.sendQuickReply(quick.press)
                XCTAssertEqual(service.sentDrafts.map(\.to), [["sender1@example.com"]], name)
                XCTAssertEqual(service.sentDrafts.first?.markdown.contains("> quoted 1"), true, name)
            }
        }
    }

    /// The hit for message 1 is open in a tab or window and is opened there
    /// again after message 2 moved to Junk and before a refresh: the
    /// conversation shows what a new tab would, and a reply being written
    /// stays. With nothing changed, or when that cannot be read, it is not
    /// loaded again.
    func testAHitOpenedAgainShowsNothingThatLeft() async throws {
        for (place, fromSpotlight) in [(OpeningPlace.tab, false), (.window, false), (.tab, true)] {
            for (isPending, change) in [true, false].flatMap({ pending in ["moves", "nothing", "not read"].map { (pending, $0) } }) {
                let name: String = "\(place), from Spotlight: \(fromSpotlight), pending: \(isPending), \(change)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                if isPending {
                    service.putFirst(1, in: 20)
                    service.setUnconfirmed([1])
                }
                let openAgain: @MainActor () async throws -> Void = {
                    if fromSpotlight {
                        await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 1))
                    } else {
                        _ = try await self.openHit(1, in: place, of: service, model)
                    }
                }
                try await openAgain()
                let reader: ReaderModel = model.activeReader
                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                await model.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For Ben")
                let loads: Int = reader.loads
                if change == "moves" {
                    service.putFirst(2, in: 21)
                }
                if change == "not read" {
                    service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
                }
                try await openAgain()

                XCTAssertEqual(model.conversationTabs.count, 1, name)
                XCTAssertEqual(reader.state.messages.map(\.id), change == "moves" ? [1] : [1, 2], name)
                XCTAssertEqual(reader.loads, change == "moves" ? loads + 1 : loads, name)
                XCTAssertEqual(reader.replyTargetID, 1, name)
                XCTAssertTrue(reader.quickReply === quick, name)
                XCTAssertEqual(quick.compose.draft.markdown.contains("For Ben"), true, name)
            }
        }
    }

    /// Reply is pressed while the conversation is loaded again for a hit
    /// that moves to Trash: it answers the hit.
    func testReplyPressedWhileAMovingHitLoadsAnswersIt() async throws {
        for place in [OpeningPlace.tab, .window] {
            let name: String = "\(place)"
            let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
            _ = try await QuickReplyFixtures.open(2, in: place, of: model)
            service.putFirst(1, in: 20)
            service.setUnconfirmed([1])
            let held: HeldCall = HeldCall()
            service.threadOutgoingHook = { held.wait() }
            let opening: Task<ReaderModel, Error> = Task { @MainActor in
                try await self.openHit(1, in: place, of: service, model)
            }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.threadOutgoingHook = nil
            let pressed: QuickReplyPlace? = model.quickReplyPlace()
            let replying: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, in: pressed) }
            // Long enough for the reply's own reads, which nothing holds.
            try await Task.sleep(for: .milliseconds(100))
            held.release()
            let reader: ReaderModel = try await opening.value
            await replying.value

            XCTAssertEqual(reader.quickReply?.compose.draft.info().to, ["sender1@example.com"], name)
            XCTAssertEqual(reader.quickReply?.compose.draft.markdown.contains("> quoted 1"), true, name)
        }
    }

    /// A refresh reads the row of the conversation opened from the Inbox
    /// (message 1), and the conversation is opened again from Junk (message
    /// 2) before that is done: Not Spam moves message 2, and message 1
    /// stays in the Inbox.
    func testALateRefreshDoesNotChangeWhatACommandMoves() async throws {
        for place in [OpeningPlace.tab, .window] {
            for whileLoading in [false, true] {
                let name: String = "\(place), while loading: \(whileLoading)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                service.putFirst(2, in: 21)
                await model.selectMailbox(10)
                let reader: ReaderModel = try await QuickReplyFixtures.open(1, in: place, of: model)
                let lookup: HeldCall = HeldCall()
                service.messageRowHook = { lookup.wait() }
                let refreshing: Task<Void, Never> = Task { @MainActor in await model.refreshConversation(in: reader) }
                try await QuickReplyFixtures.waitUntil { lookup.isWaiting }
                service.messageRowHook = nil
                await model.selectMailbox(21)
                let load: HeldCall = HeldCall()
                if whileLoading {
                    service.threadOutgoingHook = { load.wait() }
                }
                let opening: Task<ReaderModel, Error> = Task { @MainActor in
                    try await QuickReplyFixtures.open(2, in: place, of: model)
                }
                if whileLoading {
                    try await QuickReplyFixtures.waitUntil { load.isWaiting }
                    service.threadOutgoingHook = nil
                    lookup.release()
                    await refreshing.value
                    load.release()
                    _ = try await opening.value
                } else {
                    _ = try await opening.value
                    lookup.release()
                    await refreshing.value
                }

                XCTAssertEqual(reader.openedFrom, 21, name)
                XCTAssertEqual(model.actionRow?.id, 2, name)
                XCTAssertEqual(model.actionRow?.mailboxId, 21, name)
                await model.perform(.spam)
                XCTAssertEqual(try service.messageRow(messageId: 1)?.mailboxId, 10, name)
                XCTAssertEqual(try service.messageRow(messageId: 2)?.mailboxId, 10, name)
            }
        }
    }

    /// A conversation opened from the Inbox is opened again from Junk and
    /// marked unread, then moved, and the move is undone: both name the row
    /// it was opened again from, and that one is selected in Junk and open.
    func testUndoSelectsTheRowTheConversationWasOpenedAgainFrom() async throws {
        for place in [OpeningPlace.tab, .window] {
            for bulk in [false, true] where !bulk || place == .tab {
                let name: String = "\(place), bulk: \(bulk)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                service.putFirst(2, in: 21)
                await model.selectMailbox(10)
                _ = try await QuickReplyFixtures.open(1, in: place, of: model)
                await model.selectMailbox(21)
                _ = try await QuickReplyFixtures.open(2, in: place, of: model)
                await model.perform(.markUnread)
                guard case .flag(_, let marked)? = model.undo.offer?.kind else {
                    return XCTFail("No Undo for Mark Unread, \(name)")
                }
                XCTAssertEqual(marked, 2, name)
                if bulk {
                    await model.runBulk(.notSpam, on: [try XCTUnwrap(model.actionRow, name)])
                } else {
                    await model.perform(.spam)
                }
                XCTAssertEqual(try service.messageRow(messageId: 2)?.mailboxId, 10, name)
                XCTAssertTrue(model.conversationTabs.isEmpty, name)
                await model.perform(.undo)

                XCTAssertEqual(try service.messageRow(messageId: 2)?.mailboxId, 21, name)
                XCTAssertEqual(model.list.selectedID, 2, name)
                XCTAssertEqual(model.reader.state.row?.id, 2, name)
            }
        }
    }
    /// A conversation opened from Junk is opened again from the Inbox and
    /// snoozed: its tab or window closes, as one opened from the Inbox does.
    func testSnoozingAConversationOpenedAgainClosesIt() async throws {
        for place in [OpeningPlace.tab, .window] {
            let name: String = "\(place)"
            let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
            service.putFirst(2, in: 21)
            await model.selectMailbox(21)
            _ = try await QuickReplyFixtures.open(2, in: place, of: model)
            await model.selectMailbox(10)
            _ = try await QuickReplyFixtures.open(1, in: place, of: model)
            XCTAssertEqual(model.actionRow?.id, 1, name)
            await model.snoozeTargets(until: Date(timeIntervalSince1970: 4_000_000_000))

            XCTAssertEqual(service.snoozedThreads, [100: 4_000_000_000], name)
            XCTAssertTrue(model.conversationTabs.isEmpty, name)
        }
    }
}
