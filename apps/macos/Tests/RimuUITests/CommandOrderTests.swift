import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A command given right after one that moves the cursor, before the first
/// one's task ran: it acts on what the cursor moved to.
@MainActor
final class CommandOrderTests: XCTestCase {
    /// An Inbox (10) with the conversations 7, 8 and 9, an Archive (11) and a Trash (12), one conversation open.
    ///
    /// - Parameters:
    ///   - opened: The row to open.
    ///   - read: Whether the messages are read.
    /// - Returns: The fake and the model.
    private func makeApp(opened: UInt64, read: Bool = true) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Trash", kind: .trash)
        service.addMessages([7, 8, 9], to: 10, read: read)
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(opened)
        return (service, model)
    }

    /// Give two commands one after the other, as two keys do, and wait for both.
    ///
    /// - Parameters:
    ///   - first: The first command.
    ///   - second: The second one.
    ///   - yields: Whether the first one's task gets a turn in between.
    ///   - model: The app.
    private func give(_ first: MailCommand, _ second: MailCommand, yields: Bool, to model: AppModel) async {
        let moving: Task<Void, Never> = model.start(first)
        if yields {
            await Task.yield()
        }
        let acting: Task<Void, Never> = model.start(second)
        await moving.value
        await acting.value
    }

    /// `j` or `k` and at once Archive or Delete.
    func testAnActionRightAfterAMove() async {
        for (move, opened) in [(MailCommand.next, UInt64(7)), (.previous, 9)] {
            for action in [MailCommand.archive, .trash] {
                for yields in [false, true] {
                    let (service, model) = await makeApp(opened: opened)
                    await give(move, action, yields: yields, to: model)
                    let name: String = "\(move), \(action), yields: \(yields)"
                    XCTAssertEqual(service.ids(in: 10), [7, 9], name)
                    XCTAssertEqual(model.list.selectedID, 9, name)
                    XCTAssertEqual(model.reader.state.row?.id, 9, "the next row opens: \(name)")
                }
            }
        }
    }

    /// The cursor is there at once, for a command and for a reply, and its row opens once.
    func testTheRowOpensOnce() async {
        let (service, model) = await makeApp(opened: 7, read: false)
        let before: Int = service.calls.filter { $0 == "threadOutgoing" }.count
        let moving: Task<Void, Never> = model.start(.next)
        XCTAssertEqual(model.commandTarget().row?.id, 8)
        guard case .conversation(let place) = model.replyOrigin() else {
            return XCTFail("a reply has a conversation to answer")
        }
        XCTAssertEqual(place.threadID, 8)
        await moving.value
        XCTAssertEqual(model.reader.state.row?.id, 8)
        XCTAssertEqual(service.calls.filter { $0 == "threadOutgoing" }.count, before + 1)
        XCTAssertEqual(service.message(8)?.isRead, true)
    }

    /// `j` twice goes two rows down; the row passed over is not marked read.
    func testTwoMoves() async {
        let (service, model) = await makeApp(opened: 7, read: false)
        await give(.next, .next, yields: false, to: model)
        XCTAssertEqual(model.list.selectedID, 9)
        XCTAssertEqual(model.reader.state.row?.id, 9)
        XCTAssertEqual(service.message(8)?.isRead, false)
        XCTAssertEqual(service.message(9)?.isRead, true)
    }

    /// Extending the selection, or taking a row out of it, and at once Delete.
    func testAnActionRightAfterASelection() async {
        for yields in [false, true] {
            let (extended, down) = await makeApp(opened: 7)
            await give(.extendSelectionDown, .trash, yields: yields, to: down)
            XCTAssertEqual(extended.ids(in: 10), [9], "yields: \(yields)")

            let (toggled, model) = await makeApp(opened: 7)
            await model.perform(.extendSelectionDown)
            await give(.toggleSelection, .trash, yields: yields, to: model)
            XCTAssertEqual(toggled.ids(in: 10), [8, 9], "yields: \(yields)")
        }
    }

    /// `n`, `p` and their Shift forms and at once `r`: the reply answers the message moved to.
    func testAReplyRightAfterAMoveInTheConversation() async throws {
        for command in [MailCommand.nextInThread, .previousInThread, .firstInThread, .lastInThread] {
            var targets: [UInt64?] = []
            for waits in [true, false] {
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                await model.perform(.lastInThread)
                await model.perform(.previousInThread)
                let moving: Task<Void, Never> = model.start(command)
                if waits {
                    await moving.value
                }
                guard case .conversation(let place) = model.replyOrigin() else {
                    return XCTFail("a reply has a conversation to answer")
                }
                targets.append(place.target)
                await moving.value
                XCTAssertEqual(model.reader.replyTargetID, place.target)
            }
            XCTAssertEqual(targets[0], targets[1], "\(command)")
        }
    }

    /// `j` in the Outbox and at once Delete: the message moved to is cancelled.
    func testAnActionRightAfterAMoveInTheOutbox() async {
        for yields in [false, true] {
            let (service, model) = await makeApp(opened: 7)
            for (id, time) in [(Int64(30), Int64(1_700_000_300)), (31, 1_700_000_200)] {
                service.addOutboxEntry(
                    id: id, accountID: 1, subject: "Waiting", to: [Person(name: "Anna", email: "anna@example.com")],
                    queuedAt: time)
            }
            await model.outbox.refresh()
            await model.select(.outbox)
            await model.perform(.next)
            XCTAssertEqual(model.outbox.selectedID, 30)
            await give(.next, .trash, yields: yields, to: model)
            XCTAssertEqual(model.outbox.entries.map(\.id), [30], "yields: \(yields)")
        }
    }

    /// A click and at once Delete: a plain one, a ⇧-click, a ⌘-click and one on a message of a conversation.
    func testAnActionRightAfterAClick() async {
        for (click, left) in [(RowClick.Action.activate, [UInt64(7), 8]), (.selectRange, []), (.toggleSelection, [8])] {
            let (service, model) = await makeApp(opened: 7)
            let clicking: Task<Void, Never> = model.startClick(9, click)
            await model.start(.trash).value
            await clicking.value
            XCTAssertEqual(service.ids(in: 10), left, "\(click)")
        }
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addMessages([4], to: 10, read: true)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.toggleThread(1)
        await model.open(4)
        let clicking: Task<Void, Never> = model.startChildClick(row: 1, message: 2, .activate)
        XCTAssertEqual(model.list.selection, .child(row: 1, message: 2))
        XCTAssertEqual(model.commandTarget().row?.id, 1)
        await clicking.value
        XCTAssertEqual(model.reader.state.messages.filter(\.isExpanded).map(\.id), [2])
    }

    /// In a mail tab there is no list: `j` leaves the cursor behind it alone.
    func testAMoveInAMailTab() async {
        let (_, model) = await makeApp(opened: 7)
        await model.openInNewTab(9)
        await model.start(.next).value
        await model.start(.extendSelectionDown).value
        XCTAssertEqual(model.list.selectedID, 7)
        XCTAssertTrue(model.list.multi.isEmpty)
        XCTAssertEqual(model.reader.state.row?.id, 7)
    }
}
