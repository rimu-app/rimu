import RimuCore
import XCTest

@testable import RimuUI

/// Which of several openings, reads and refreshes of a conversation that is
/// open in a tab counts, when they end in another order than they were
/// asked for or one of them fails.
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
        for (held, later) in ["row", "conversation"].flatMap({ [($0, "picked"), ($0, "focused")] }) {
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

    /// Message 2, which is answered already, is picked again and its
    /// conversation is read; then message 1 of it, or message 9 of another
    /// one, is picked and its row is looked up. The later pick is answered,
    /// whichever read ends first, also when message 2's conversation has
    /// changed in the store and is loaded again.
    func testAnEarlierPickThatEndsFirstLeavesTheLaterOneItsPlace() async throws {
        for later in [UInt64(1), 9] {
            for changes in [false, true] {
                for earlierEndsFirst in [true, false] {
                    let name: String = "\(later) picked later, changed: \(changes), the earlier ends first: \(earlierEndsFirst)"
                    let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                    service.addMessages([9], to: 10, read: true)
                    service.setThread([9], threadId: 900)
                    await model.refreshLive()
                    await pick(2, in: model)
                    if changes {
                        QuickReplyFixtures.add(3, read: true, to: service)
                    }
                    let conversation: HeldCall = HeldCall()
                    service.threadMessagesHook = { conversation.wait() }
                    let earlier: Task<Void, Never> = Task { @MainActor in await self.pick(2, in: model) }
                    try await QuickReplyFixtures.waitUntil { conversation.isWaiting }
                    service.threadMessagesHook = nil
                    let row: HeldCall = HeldCall()
                    service.messageRowHook = { row.wait() }
                    let last: Task<Void, Never> = Task { @MainActor in await self.pick(later, in: model) }
                    try await QuickReplyFixtures.waitUntil { row.isWaiting }
                    service.messageRowHook = nil
                    for (hold, task) in earlierEndsFirst ? [(conversation, earlier), (row, last)] : [(row, last), (conversation, earlier)] {
                        hold.release()
                        await task.value
                    }

                    let reader: ReaderModel = model.activeReader
                    XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [later], name)
                    XCTAssertEqual(reader.replyTargetID, later, name)
                    try await assertReplyGoes(to: later, from: model, service, name)
                }
            }
        }
    }

    /// Two conversations are open in tabs, message 2 in front is picked in
    /// Spotlight again, and while its row is looked up the other tab, or a
    /// message in the mailbox tab, is chosen: that stays in front as it is
    /// and is answered. Chosen after the pick has ended, it is too.
    func testATabChosenDuringAPickStaysInFront() async throws {
        for later in ["other tab", "other tab in the menu", "mailbox tab", "there and back"] {
            for earlierEndsFirst in [false, true] {
                let name: String = "\(later), the earlier ends first: \(earlierEndsFirst)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
                service.addMessages([9], to: 10, read: true)
                service.setThread([9], threadId: 900)
                await model.refreshLive()
                await pick(9, in: model)
                await pick(2, in: model)
                let hold: HeldCall = HeldCall()
                service.messageRowHook = { hold.wait() }
                let earlier: Task<Void, Never> = Task { @MainActor in await self.pick(2, in: model) }
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                service.messageRowHook = nil
                if earlierEndsFirst {
                    hold.release()
                    await earlier.value
                }
                switch later {
                case "other tab":
                    XCTAssertTrue(model.handleTabKey(.select(2)), name)
                case "other tab in the menu":
                    model.tabs.openMenu()
                    model.tabs.chooseMenuRow(1)
                case "mailbox tab":
                    XCTAssertTrue(model.handleTabKey(.select(1)), name)
                    await model.open(9)
                default:
                    XCTAssertTrue(model.handleTabKey(.select(2)), name)
                    XCTAssertTrue(model.handleTabKey(.select(3)), name)
                    _ = await model.activeReader.focus(by: -1)
                }
                let chosen: ReaderModel = model.activeReader
                hold.release()
                await earlier.value

                XCTAssertTrue(model.activeReader === chosen, name)
                let answered: UInt64 = later == "there and back" ? 1 : 9
                XCTAssertEqual(chosen.replyTargetID, answered, name)
                try await assertReplyGoes(to: answered, from: model, service, name)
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
    /// The app is in front, message 2 is unread, and the first read fails
    /// when message 1 is picked. After the refresh only message 1 is
    /// expanded and message 2 is unread still, as without the failure. A
    /// message that arrives after that is expanded and read.
    func testARefreshAfterAFailedReadExpandsNoOlderUnreadMail() async throws {
        for (movedTo, isOpen) in [(Int64(20), true), (21, true), (10, true), (20, false)] {
            for fails in [true, false] {
                let name: String = "mailbox \(movedTo), open before: \(isOpen), fails: \(fails)"
                let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes(isAppActive: true)
                if isOpen {
                    await pick(2, in: model)
                }
                service.updateMessage(2) { $0.isRead = false }
                if movedTo != 10 {
                    service.putFirst(1, in: movedTo)
                }
                service.setUnconfirmed([1])
                if fails {
                    service.threadMessagesHook = { [weak service] in
                        service?.threadMessagesHook = nil
                        throw RimuError.Storage(message: "disk I/O error")
                    }
                }
                await pick(1, in: model)
                let reader: ReaderModel = model.activeReader
                XCTAssertEqual(reader.state.messages.map(\.id), fails ? [1] : [1, 2], name)
                await model.refreshLive()

                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1], name)
                XCTAssertEqual(service.message(2)?.isRead, false, name)
                XCTAssertEqual(reader.replyTargetID, 1, name)
                QuickReplyFixtures.add(3, read: false, to: service)
                await model.refreshLive()
                XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1, 3], name)
                XCTAssertEqual(service.message(3)?.isRead, true, name)
                XCTAssertEqual(service.message(2)?.isRead, false, name)
            }
        }
    }

    /// The same failure, then Reply: it answers message 1.
    func testReplyAfterAFailedReadAnswersThePickedMessage() async throws {
        for movedTo in [Int64(20), 21, 10] {
            let name: String = "mailbox \(movedTo)"
            let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes(isAppActive: true)
            await pick(2, in: model)
            service.updateMessage(2) { $0.isRead = false }
            if movedTo != 10 {
                service.putFirst(1, in: movedTo)
            }
            service.setUnconfirmed([1])
            service.threadMessagesHook = { [weak service] in
                service?.threadMessagesHook = nil
                throw RimuError.Storage(message: "disk I/O error")
            }
            await pick(1, in: model)
            await model.refreshLive()
            try await assertReplyGoes(to: 1, from: model, service, name)
        }
    }
    /// Message 1 is picked while it waits in the Inbox, its conversation is
    /// read again after a failure, and then it moves to Trash. The first
    /// read that succeeds decides that the conversation was opened from the
    /// Inbox, whoever made it and whatever ends later: message 1 leaves,
    /// and Reply answers message 2.
    func testTheFirstReadThatSucceedsDecidesTheMailbox() async throws {
        for first in ["refresh", "reply", "overlapping refreshes", "reply during a refresh", "reply during the load"] {
            let (service, model): (FakeMailService, AppModel) = await QuickReplyFixtures.makeMailboxes()
            await pick(2, in: model)
            let reader: ReaderModel = model.activeReader
            service.setUnconfirmed([1])
            let hold: HeldCall = HeldCall()
            let later: HeldCall = HeldCall()
            var waiting: [Task<Void, Never>] = []
            if first == "reply during the load" {
                service.threadMessagesHook = { hold.wait() }
                waiting.append(Task { @MainActor in await self.pick(1, in: model) })
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                service.threadMessagesHook = nil
                await model.openQuickReply(nil, in: model.quickReplyPlace())
            } else {
                service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
                await pick(1, in: model)
                service.threadMessagesHook = nil
            }
            switch first {
            case "refresh":
                await model.refreshConversation(in: reader)
            case "reply":
                await model.openQuickReply(nil, in: model.quickReplyPlace())
            case "overlapping refreshes":
                // Read before the move, and shown after it.
                service.threadOutgoingHook = { hold.wait() }
                waiting.append(Task { @MainActor in await model.refreshConversation(in: reader) })
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            case "reply during a refresh":
                service.threadMessagesHook = { hold.wait() }
                waiting.append(Task { @MainActor in await model.refreshConversation(in: reader) })
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                service.threadMessagesHook = nil
                await model.openQuickReply(nil, in: model.quickReplyPlace())
            default:
                break
            }
            if reader.quickReply != nil {
                XCTAssertEqual(reader.quickReply?.compose.draft.info().to, ["sender1@example.com"], first)
                model.closeQuickReply()
            }
            service.putFirst(1, in: 20)
            if first == "overlapping refreshes" {
                service.threadOutgoingHook = { later.wait() }
                waiting.append(Task { @MainActor in await model.refreshConversation(in: reader) })
                try await QuickReplyFixtures.waitUntil { later.isWaiting }
                service.threadOutgoingHook = nil
            }
            hold.release()
            await waiting.first?.value
            later.release()
            await waiting.last?.value
            if waiting.isEmpty {
                // Nothing that is under way hears of the move.
                await model.refreshLive()
            }

            XCTAssertEqual(reader.openedFrom, 10, first)
            XCTAssertEqual(reader.state.messages.map(\.id), [2], first)
            XCTAssertEqual(reader.replyTargetID, 2, first)
            try await assertReplyGoes(to: 2, from: model, service, first)
        }
    }
}
