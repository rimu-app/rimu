import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A tab chosen while something is under way where the user was: that goes
/// on there, and the commands after the choice are about the tab alone.
@MainActor
final class TabChoiceTests: XCTestCase {
    /// The Inbox with 7, 8 and 9 and a mail tab of 8 behind it.
    ///
    /// - Parameter desk: What records the printing.
    /// - Returns: The fake, the app and the tab.
    private func makeApp(desk: RecordingDesk = RecordingDesk()) async throws -> (FakeMailService, AppModel, MailTab) {
        let (service, model) = await CommandOrderFixtures.makeApp(desk: desk)
        await model.openInNewTab(8)
        model.tabs.selectMailbox()
        return (service, model, try XCTUnwrap(model.tabs.tabs.first))
    }

    /// Print waits for a conversation to load when another tab is chosen: a
    /// command there does not wait, and what was to be printed is printed.
    func testACommandInAnotherTabDoesNotWaitForAConversation() async throws {
        let desk: RecordingDesk = RecordingDesk()
        let (service, model, tab) = try await makeApp(desk: desk)
        let hold: HeldCall = HeldCall()
        service.threadOutgoingHook = { hold.wait() }
        let opening: Task<Void, Never> = model.startClick(9, .activate)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        service.threadOutgoingHook = nil
        let printing: Task<Void, Never> = model.start(.print)
        model.tabs.activate(tab)
        await model.start(.trash).value
        XCTAssertEqual(service.ids(in: 10), [7, 9])
        XCTAssertTrue(model.tabs.tabs.isEmpty)
        XCTAssertNil(model.notice)
        hold.release()
        await opening.value
        await printing.value
        XCTAssertEqual(desk.printed, [[9]])
        XCTAssertNil(model.commandOrder.running)
    }

    /// The conversation being archived in the list is open in the tab that
    /// is chosen: Delete there comes after the move, and is carried out also
    /// when the move is refused. It was not given in the list.
    func testTheSameConversationIsWaitedFor() async throws {
        for fails in [false, true] {
            let (service, model, tab) = try await makeApp()
            await model.open(8)
            if fails {
                service.failArchive(with: RimuError.Storage(message: "no such table"))
            }
            let hold: HeldCall = HeldCall()
            service.archiveThreadHook = { hold.wait() }
            let archiving: Task<Void, Never> = model.start(.archive)
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            model.tabs.activate(tab)
            XCTAssertTrue(model.mustWait(.trash, in: model.commandOrder), "fails: \(fails)")
            let deleting: Task<Void, Never> = model.start(.trash)
            try await Task.sleep(for: .milliseconds(5))
            XCTAssertEqual(service.ids(in: 10), [7, 8, 9], "fails: \(fails)")
            hold.release()
            await archiving.value
            await deleting.value
            XCTAssertEqual(service.ids(in: 10), [7, 9], "fails: \(fails)")
            XCTAssertNil(model.commandOrder.running)
        }
    }

    /// A move in the list is refused after another tab was chosen and Delete
    /// given there: the tab's conversation goes, the list's stays.
    func testAFailureInTheListDropsNothingInATab() async throws {
        let (service, model, tab) = try await makeApp()
        service.failArchive(with: RimuError.Storage(message: "no such table"))
        let hold: HeldCall = HeldCall()
        service.archiveThreadHook = { hold.wait() }
        let archiving: Task<Void, Never> = model.start(.archive)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        model.tabs.activate(tab)
        let tasks: [Task<Void, Never>] = [archiving, model.start(.nextInThread), model.start(.trash)]
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [7, 9])
        XCTAssertTrue(model.tabs.tabs.isEmpty)
    }

    /// Back in the mailbox tab before a move there is over, the next command waits for it again.
    func testBackInTheListItsMoveIsWaitedForAgain() async throws {
        let (service, model, tab) = try await makeApp()
        let hold: HeldCall = HeldCall()
        service.archiveThreadHook = { hold.wait() }
        let archiving: Task<Void, Never> = model.start(.archive)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        model.tabs.activate(tab)
        XCTAssertFalse(model.mustWait(.archive, in: model.commandOrder))
        model.tabs.selectMailbox()
        XCTAssertTrue(model.mustWait(.archive, in: model.commandOrder))
        service.archiveThreadHook = nil
        let next: Task<Void, Never> = model.start(.trash)
        hold.release()
        await archiving.value
        await next.value
        XCTAssertEqual(service.ids(in: 10), [9], "8 came under the cursor")
        XCTAssertNil(model.commandOrder.running)
    }

    /// `j` past the last row read, and Select All, still end in the list
    /// when a tab is chosen before its rows are there; a row clicked after that ends them.
    func testAStepGoesOnBehindATab() async throws {
        for command in [MailCommand.next, .selectAll] {
            for isClicked in [false, true] {
                let name: String = "\(command), a row clicked after: \(isClicked)"
                let (service, model) = await CommandOrderFixtures.makeApp()
                service.addMessages(Array(100...400), to: 10, read: true)
                await model.refreshLive()
                await model.openInNewTab(8)
                model.tabs.selectMailbox()
                let last: UInt64 = try XCTUnwrap(model.list.rows.last?.id)
                let read: Int = model.list.rows.count
                await model.open(last)
                try XCTSkipIf(model.list.rows.count == 301 + 3, "all rows fit one page")
                await model.list.show(model.list.source)
                XCTAssertEqual(model.list.rows.count, read, name)
                model.list.select(last)
                service.listHold.holdNext()
                let stepping: Task<Void, Never> = model.start(command)
                try await QuickReplyFixtures.waitUntil { service.listHold.isHolding }
                model.tabs.activate(try XCTUnwrap(model.tabs.tabs.first))
                XCTAssertNil(model.commandOrder.running, name)
                if isClicked {
                    model.tabs.selectMailbox()
                    await model.startClick(9, .activate).value
                }
                service.listHold.release()
                await stepping.value
                if isClicked {
                    XCTAssertEqual(model.list.selectedID, 9, name)
                    XCTAssertTrue(model.list.multi.isEmpty, name)
                } else if command == .next {
                    XCTAssertEqual(model.list.selectedID, model.list.rows[read].id, name)
                } else {
                    XCTAssertEqual(model.list.multi.count, 304, name)
                }
                XCTAssertEqual(model.tabs.active == nil, isClicked, name)
            }
        }
    }
}
