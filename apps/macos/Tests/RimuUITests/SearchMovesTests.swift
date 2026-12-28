import CoreGraphics
import RimuCore
import XCTest

@testable import RimuUI

/// Moving mail from search results: a row stays while the search still finds its message.
@MainActor
final class SearchMovesTests: XCTestCase {
    /// The Inbox.
    private let inbox: Int64 = 10
    /// A folder.
    private let folder: Int64 = 12
    /// The Spam folder.
    private let spam: Int64 = 17

    /// One account whose Inbox holds the read messages 1 to 5, 4 and 5 in one
    /// conversation. These searches find them all, wherever the query looks:
    /// "mail", "mail in:inbox", "mail in:all" and "mail is:unread".
    ///
    /// - Parameters:
    ///   - query: The search to show.
    ///   - unread: Messages that are unread.
    ///   - pageSize: Rows per window.
    /// - Returns: The fake and the model, showing the results.
    private func makeApp(
        searching query: String = "mail", unread: Set<UInt64> = [], pageSize: UInt32 = MessageListModel.defaultPageSize
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: folder, accountID: 1, name: "Plans", kind: .folder)
        service.addMailbox(id: 15, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 16, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: spam, accountID: 1, name: "Spam", kind: .junk)
        service.addMessages([1, 2, 3, 4, 5], to: inbox, read: true)
        for id in unread {
            service.updateMessage(id) { $0.isRead = false }
        }
        service.setThread([4, 5], threadId: 400)
        let hits: [UInt64] = [1, 2, 3, 4, 5]
        service.setSearchHits("mail", hits, in: .plain)
        service.setSearchHits("mail in:inbox", hits, in: FakeSearchScope(mailbox: inbox))
        service.setSearchHits("mail label:plans", hits, in: FakeSearchScope(mailbox: folder))
        service.setSearchHits("mail in:all", hits, in: .all)
        service.setSearchHits("mail is:unread", hits, in: .unread)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            pageSize: pageSize,
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.applySearch(query)
        return (service, model)
    }

    /// Type another query and wait for its results.
    ///
    /// - Parameters:
    ///   - query: The query.
    ///   - model: The app.
    private func search(_ query: String, in model: AppModel) async {
        model.updateSearch(query)
        await model.searchTask?.value
    }

    /// The listed rows.
    ///
    /// - Parameter model: The app.
    /// - Returns: Their ids, in order.
    private func rows(_ model: AppModel) -> [UInt64] {
        model.list.rows.map(\.id)
    }

    /// Choose an item in the right-click menu of a row.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - id: The row.
    ///   - model: The app.
    private func choose(_ item: RowMenuItem, on id: UInt64, in model: AppModel) async {
        model.openRowMenu(.conversation(id), at: .zero)
        await model.chooseRowMenu(item)
    }

    /// Move the rows a command acts on to the folder, with the picker.
    ///
    /// - Parameter model: The app.
    private func moveToFolder(_ model: AppModel) async throws {
        await model.perform(.move)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.mailboxID == folder })))
    }

    // MARK: What stays and what leaves

    /// `e` on the open result: it stays, as it is now, and the next one opens. Undo goes back to it.
    func testArchiveByTheKeyKeepsTheRow() async {
        let (service, model) = await makeApp()
        await model.open(2)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [1, 3, 4, 5])
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertNil(model.list.rows[1].mailboxId, "the server has not confirmed where it is")
        XCTAssertEqual(model.list.searchTotal, 5)
        XCTAssertEqual(model.list.selectedID, 3)
        XCTAssertEqual(model.reader.state.row?.id, 3)

        await model.perform(.undo)
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows[1].mailboxId, inbox)
        XCTAssertEqual(model.list.selectedID, 2)
    }

    /// Archive in the menu of a result that is not open: it stays, and so does what is open.
    func testArchiveByTheMenuKeepsTheRow() async {
        let (service, model) = await makeApp()
        await model.open(2)
        await choose(.archive, on: 4, in: model)
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 3, 5], "only that message")
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertNil(model.list.rows[3].mailboxId)
        XCTAssertEqual(model.list.selectedID, 2)
        XCTAssertEqual(model.reader.state.row?.id, 2)
    }

    /// Archive with several selected: they stay, the selection does not, and the row after them opens.
    func testArchiveOfASelectionKeepsTheRows() async {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.selectRange(to: 3)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [4, 5])
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertTrue(model.list.multi.isEmpty)
        XCTAssertEqual(model.list.selectedID, 4)
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 1)
    }

    /// A search in the Inbox loses what is archived, one row or several.
    func testASearchInTheInboxLosesArchivedMail() async {
        let (_, model) = await makeApp(searching: "mail in:inbox")
        await model.open(2)
        await model.perform(.archive)
        XCTAssertEqual(rows(model), [1, 3, 4, 5])
        XCTAssertEqual(model.list.searchTotal, 4)
        XCTAssertEqual(model.list.selectedID, 3)
        await choose(.archive, on: 5, in: model)
        XCTAssertEqual(rows(model), [1, 3, 4])
        XCTAssertEqual(model.list.selectedID, 3)
        await model.selectRange(to: 4)
        await model.perform(.archive)
        XCTAssertEqual(rows(model), [1])
        XCTAssertEqual(model.list.selectedID, 1)
        await model.perform(.archive)
        XCTAssertEqual(rows(model), [])
        XCTAssertNil(model.list.selectedID)
        XCTAssertEqual(model.reader.state, .empty)
        XCTAssertEqual(model.list.searchTotal, 0)
    }

    /// Delete and Spam take the row away, unless the search looks there too; Undo brings it back.
    func testDeleteAndSpam() async {
        for command in [MailCommand.trash, .spam] {
            for (query, isHidden) in [("mail", true), ("mail in:all", false)] {
                let name: String = "\(command) in \(query)"
                let (_, model) = await makeApp(searching: query)
                await model.open(2)
                await model.perform(command)
                XCTAssertEqual(rows(model), isHidden ? [1, 3, 4, 5] : [1, 2, 3, 4, 5], name)
                XCTAssertEqual(model.list.selectedID, 3, name)
                await model.perform(.undo)
                XCTAssertEqual(rows(model), [1, 2, 3, 4, 5], name)
                XCTAssertEqual(model.list.selectedID, 2, name)
                XCTAssertEqual(model.reader.state.row?.id, 2, name)
            }
        }
    }

    /// Not Spam keeps the row in a search that looks everywhere.
    func testNotSpamKeepsTheRow() async {
        let (service, model) = await makeApp(searching: "mail in:all")
        await model.open(2)
        await model.perform(.spam)
        XCTAssertEqual(service.ids(in: spam), [2])
        await model.open(2)
        await model.perform(.spam)
        XCTAssertEqual(service.ids(in: spam), [])
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows[1].mailboxId, inbox)
    }

    /// Move takes the conversation: each of its rows is settled, and the cursor skips them all.
    func testMoveSettlesTheWholeConversation() async throws {
        let (service, model) = await makeApp()
        await model.open(4)
        try await moveToFolder(model)
        XCTAssertEqual(service.ids(in: folder).sorted(), [4, 5])
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows.map(\.mailboxId), [inbox, inbox, inbox, folder, folder])
        XCTAssertEqual(model.list.selectedID, 3, "5 went with it")

        let (_, inInbox) = await makeApp(searching: "mail in:inbox")
        await inInbox.open(4)
        try await moveToFolder(inInbox)
        XCTAssertEqual(rows(inInbox), [1, 2, 3])
        XCTAssertEqual(inInbox.list.selectedID, 3)
        await inInbox.perform(.undo)
        XCTAssertEqual(rows(inInbox), [1, 2, 3, 4, 5])
    }

    /// A label taken off: the row stays in a search for words and leaves one for that label,
    /// also when it is known by another mailbox.
    func testRemovingALabel() async {
        for (query, stays) in [("mail", true), ("mail label:plans", false)] {
            for isInInbox in [true, false] {
                let name: String = "\(query), in the Inbox: \(isInInbox)"
                let (service, model) = await makeApp()
                service.addCopy(of: 1, in: folder)
                service.addCopy(of: 2, in: folder)
                if !isInInbox {
                    _ = try? service.moveThreadTo(mailboxId: inbox, threadId: service.message(1)?.threadId ?? 0, destinationId: 16)
                }
                await search("other", in: model)
                await search(query, in: model)
                await model.open(1)
                await model.runBulk(
                    .removeLabel(name: "Plans", leavesList: false), on: [model.list.rows[0]], destination: folder)
                XCTAssertFalse(service.ids(in: folder).contains(1), name)
                XCTAssertEqual(rows(model), stays ? [1, 2, 3, 4, 5] : [2], name)
                XCTAssertEqual(model.list.selectedID, stays ? 1 : 2, name)
                XCTAssertEqual(model.reader.state.row?.id, stays ? 1 : 2, name)
            }
        }
    }

    // MARK: The cursor

    /// `e` again and again goes through the results, then stays on the last with its message open.
    func testArchivingAgainAndAgain() async {
        let (service, model) = await makeApp()
        await model.open(3)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 4)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 5)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 2, "3 and 4 are done")
        await model.perform(.archive)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [])
        XCTAssertEqual(model.list.selectedID, 1)
        XCTAssertEqual(model.reader.state.row?.id, 1)
        XCTAssertFalse(model.reader.state.messages.isEmpty)
        XCTAssertNil(model.notice)

        await model.perform(.archive)
        XCTAssertEqual(model.notice, AppModel.noMailboxForActions)
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 1)
    }

    /// The same with keys faster than the store: each takes one message, and none is lost.
    func testKeysFasterThanTheSearch() async {
        let (service, model) = await makeApp()
        await model.open(1)
        let tasks: [Task<Void, Never>] = (0..<4).map { _ in model.start(.archive) }
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: inbox), [5])
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 5)
        XCTAssertEqual(model.undo.history.entries.count, 4)
    }

    /// Delete and at once `k`: the step does not land on the row that is leaving.
    func testAStepRightAfterDelete() async {
        let (_, model) = await makeApp()
        await model.open(2)
        let tasks: [Task<Void, Never>] = [model.start(.trash), model.start(.previous)]
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(rows(model), [1, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 1)
    }

    /// A row chosen while the open one is still being moved: that one leaves
    /// the selection, as it leaves a mailbox, and the next command takes the others.
    func testARowChosenRightAfterAMove() async throws {
        let firsts: [(command: MailCommand, last: MailCommand)] = [
            (.archive, .spam), (.spam, .spam), (.trash, .spam), (.archive, .archive), (.spam, .trash),
        ]
        for (command, last) in firsts {
            for action in [RowClick.Action.toggleSelection, .selectRange] {
                let name: String = "\(command), \(action), \(last)"
                let (service, model) = await makeApp()
                await model.open(1)
                service.callHold.holdNext()
                let moving: Task<Void, Never> = model.start(command)
                try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
                let click: Task<Void, Never> = model.startClick(3, action)
                let next: Task<Void, Never> = model.start(last)
                service.callHold.cancel()
                for task in [moving, click, next] {
                    await task.value
                }
                XCTAssertEqual(service.ids(in: inbox), action == .selectRange ? [4, 5] : [2, 4, 5], name)
                XCTAssertNil(model.notice, name)
                XCTAssertEqual(selected(model), [], name)
            }
        }
    }

    /// Unread mail above takes the cursor up, but not onto or because of a row that was archived.
    func testUnreadMailAbove() async {
        let (_, model) = await makeApp(unread: [1, 2, 3])
        await choose(.archive, on: 2, in: model)
        await model.open(3)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 1)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 4)
    }

    /// Undo makes the row one to go to again, and only that one.
    func testUndoForgetsTheMove() async {
        let (_, model) = await makeApp()
        await model.open(4)
        await model.perform(.archive)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 3)
        await model.perform(.undo)
        XCTAssertEqual(model.list.selectedID, 5)
        await model.open(3)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 5, "4 is still archived")
    }

    /// Undo came too late for one of two: the cursor may go to the other again, and still skips that one.
    func testUndoOfAPartForgetsThatPart() async throws {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.selectRange(to: 2)
        await model.perform(.archive)
        guard case .move(.group(let ids), _) = model.undo.offer?.kind else {
            return XCTFail("no move to undo")
        }
        service.forgetUndo(of: try XCTUnwrap(ids.last))
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: inbox), [1, 3, 4, 5])
        XCTAssertEqual(model.notice, AppModel.tooLateToUndo)
        XCTAssertEqual(model.list.selectedID, 1)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 3, "2 is still archived")
    }

    /// Undo came too late for the first of several: the cursor goes to one that came back, not to the first.
    func testUndoOfAllButTheFirstGoesToOneThatCameBack() async throws {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.selectRange(to: 3)
        await model.perform(.archive)
        guard case .move(.group(let ids), _) = model.undo.offer?.kind else {
            return XCTFail("no move to undo")
        }
        service.forgetUndo(of: try XCTUnwrap(ids.first))
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: inbox), [2, 3, 4, 5])
        XCTAssertEqual(model.notice, AppModel.tooLateToUndo)
        XCTAssertEqual(model.list.selectedID, 2)
        XCTAssertEqual(model.reader.state.row?.id, 2)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 3)
    }

    /// Undo came too late for all of them: none came back, and the cursor stays where it is.
    func testUndoOfNothingLeavesTheCursor() async {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.selectRange(to: 2)
        await model.perform(.archive)
        guard case .move(.group(let ids), _) = model.undo.offer?.kind else {
            return XCTFail("no move to undo")
        }
        for id in ids {
            service.forgetUndo(of: id)
        }
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: inbox), [3, 4, 5])
        XCTAssertEqual(model.notice, AppModel.tooLateToUndo)
        XCTAssertEqual(model.list.selectedID, 3)
        XCTAssertEqual(model.reader.state.row?.id, 3)
    }

    /// The same when the list cannot be read after it: no one knows which came back, so both are skipped.
    func testUndoOfAPartThatCannotBeRead() async throws {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.selectRange(to: 2)
        await model.perform(.archive)
        guard case .move(.group(let ids), _) = model.undo.offer?.kind else {
            return XCTFail("no move to undo")
        }
        service.forgetUndo(of: try XCTUnwrap(ids.last))
        service.failSearch(with: CocoaError(.fileReadUnknown))
        await model.perform(.undo)
        service.failSearch(with: nil)
        await model.open(3)
        await model.perform(.archive)
        await model.perform(.archive)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [1])
        XCTAssertEqual(model.list.selectedID, 5)
    }

    /// Another search begins anew.
    func testAnotherSearchForgetsTheMoves() async {
        let (_, model) = await makeApp(searching: "mail in:all")
        await model.open(2)
        await model.perform(.archive)
        await search("mail", in: model)
        await model.open(3)
        await model.perform(.trash)
        await model.perform(.trash)
        await model.perform(.trash)
        XCTAssertEqual(rows(model), [1, 2])
        XCTAssertEqual(model.list.selectedID, 2)
    }

    /// The last result goes to Trash while archived ones are listed: the reading pane is empty, as with no results.
    func testDeletingTheLastOneLeft() async {
        let (_, model) = await makeApp()
        await model.open(1)
        await model.selectRange(to: 4)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 5)
        await model.perform(.trash)
        XCTAssertEqual(rows(model), [1, 2, 3, 4])
        XCTAssertNil(model.list.selectedID)
        XCTAssertEqual(model.reader.state, .empty)
    }

    // MARK: The other rows

    /// Under `is:unread` a message is not found any more once it is open. It
    /// stays all the same when another one is archived, and the open one is not closed.
    func testOpenedMailStaysUnderUnread() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5])
        await model.open(5)
        XCTAssertEqual(service.message(5)?.isRead, true)
        await model.perform(.archive)
        XCTAssertEqual(rows(model), [1, 2, 3, 4], "5 is read, so the search does not find it")
        XCTAssertEqual(model.list.selectedID, 4)
        await choose(.archive, on: 1, in: model)
        XCTAssertEqual(rows(model), [1, 2, 3, 4], "1 is unread")
        XCTAssertEqual(service.message(4)?.isRead, true)
        XCTAssertEqual(model.list.selectedID, 4)
        XCTAssertEqual(model.reader.state.row?.id, 4)
        XCTAssertEqual(model.list.searchTotal, 4, "with the one that stays though it is read")
    }

    /// Only what moved is settled: the open message of the same conversation,
    /// in another folder, stays though it is read and so not found any more.
    func testMovingAnotherMessageOfTheOpenConversation() async throws {
        let (service, model) = await makeApp(searching: "other", unread: [1, 2, 3, 4, 5])
        service.putFirst(5, in: 16)
        await search("mail is:unread", in: model)
        XCTAssertEqual(model.list.rows.map(\.mailboxId), [inbox, inbox, inbox, inbox, 16])
        await model.open(4)
        await model.runBulk(.move(folder: "Plans"), on: [model.list.rows[4]], destination: folder)
        XCTAssertEqual(service.ids(in: folder), [5])
        XCTAssertTrue(service.ids(in: inbox).contains(4))
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows.last?.mailboxId, folder)
        XCTAssertEqual(model.list.selectedID, 4)
        XCTAssertEqual(model.reader.state.row?.id, 4)
    }

    /// Mail that arrived meanwhile ranks above a moved row: it stays all the same, for the search still finds it.
    func testAMovedRowBehindNewArrivals() async {
        for isOpen in [false, true] {
            let (service, model) = await makeApp(pageSize: 1)
            await model.open(1)
            await model.open(2)
            XCTAssertEqual(rows(model), [1, 2, 3])
            if isOpen {
                await model.open(1)
            }
            service.addMessages([7, 8, 9, 10, 11], to: 16, read: true)
            service.setSearchHits("mail", [7, 8, 9, 10, 11, 1, 2, 3, 4, 5], in: .plain)
            await choose(.archive, on: 1, in: model)
            // Opening the next one can have read on.
            XCTAssertEqual(rows(model).filter { $0 < 6 }.prefix(3), [1, 2, 3], "open: \(isOpen)")
            XCTAssertNil(model.list.rows.first { $0.id == 1 }?.mailboxId, "as it is now")
            XCTAssertEqual(model.list.selectedID, 2)

            await choose(.trash, on: 3, in: model)
            XCTAssertFalse(rows(model).contains(3), "one that is gone leaves")
            await model.list.reload()
            XCTAssertEqual(model.list.searchTotal, 9)
        }
    }

    /// The results rank in another order than they are listed: an archived
    /// row stays wherever it is found now, and a deleted one leaves.
    func testAMovedRowAfterTheOrderChanged() async {
        for (command, stays) in [(RowMenuItem.archive, true), (.trash, false)] {
            let (service, model) = await makeApp(pageSize: 2)
            service.addMessages([7], to: 16, read: true)
            service.setSearchHits("mail", [7, 2, 3, 4, 5, 1], in: .plain)
            await choose(command, on: 1, in: model)
            XCTAssertEqual(rows(model).contains(1), stays, "\(command)")
            XCTAssertTrue(rows(model).contains(2), "\(command)")
            while !model.list.reachedEnd {
                await model.list.loadMore()
            }
            XCTAssertEqual(rows(model).sorted(), stays ? [1, 2, 3, 4, 5, 7] : [2, 3, 4, 5, 7], "\(command)")
            XCTAssertEqual(model.list.searchTotal, stays ? 6 : 5, "\(command)")
        }
    }

    /// A moved row is asked about by itself: the results are not read for it,
    /// however many there are, and the excerpt of one that stays is kept.
    func testAMovedRowIsAskedAbout() async {
        for (command, stays) in [(RowMenuItem.archive, true), (.trash, false)] {
            let (service, model) = await makeApp(pageSize: 2)
            let snippet: [SnippetPart] = model.list.rows[1].snippet
            XCTAssertFalse(snippet.isEmpty)
            let reads: Int = service.calls.count { $0 == "search" }
            await choose(command, on: 2, in: model)
            XCTAssertEqual(rows(model), stays ? [1, 2] : [1], "\(command)")
            XCTAssertEqual(model.list.rows.first { $0.id == 2 }?.snippet, stays ? snippet : nil, "\(command)")
            XCTAssertEqual(model.list.searchTotal, stays ? 5 : 4, "\(command)")
            XCTAssertEqual(service.calls.count { $0 == "searchAmong" }, 1, "\(command)")
            XCTAssertEqual(service.calls.count { $0 == "search" }, reads, "\(command)")
        }
    }

    /// The question names the order of the results, which decides whether
    /// mail found by meaning alone is among them.
    func testAMovedRowIsAskedAboutInTheOrderShown() async {
        for sort in SearchResultsSort.allCases {
            let (service, model) = await makeApp()
            await model.startSorting(by: sort).value
            await choose(.archive, on: 2, in: model)
            XCTAssertEqual(service.searchAmongSorts, [sort.core], "\(sort)")
        }
    }

    /// By date, mail found by meaning alone is listed only while no message
    /// has the words: it comes when the last one leaves, and goes with Undo.
    func testMailFoundByMeaningFollowsTheLastWordMatch() async throws {
        for sort in [SearchResultsSort.newestFirst, .oldestFirst] {
            let (service, model) = await makeApp(searching: "mail in:inbox")
            service.setSearchDetails("mail in:inbox", meaningOnly: [3, 4, 5])
            await model.startSorting(by: sort).value
            XCTAssertEqual(rows(model), [1, 2])

            await choose(.archive, on: 1, in: model)
            XCTAssertEqual(rows(model), [2], "\(sort)")
            XCTAssertEqual(model.list.searchTotal, 1)
            await choose(.archive, on: 2, in: model)
            XCTAssertEqual(rows(model), [3, 4, 5], "\(sort)")
            XCTAssertEqual(model.list.searchTotal, 3)
            XCTAssertTrue(model.list.reachedEnd)
            XCTAssertNil(model.list.selectedID, "nothing opens by itself")

            await model.perform(.undo)
            XCTAssertEqual(rows(model), [2], "\(sort)")
            XCTAssertEqual(model.list.searchTotal, 1)
        }
    }

    /// So it does when the only rows left are ones the search does not find
    /// any more, such as an open message under `is:unread`. They stay.
    func testMailFoundByMeaningJoinsARowThatWasRead() async throws {
        let query: String = "mail in:inbox is:unread"
        for sort in [SearchResultsSort.newestFirst, .oldestFirst] {
            let (service, model) = await makeApp(unread: [1, 2, 3])
            service.setSearchHits(query, [1, 2, 3], in: FakeSearchScope(mailbox: inbox, isUnread: true))
            service.setSearchDetails(query, meaningOnly: [3])
            await search(query, in: model)
            await model.startSorting(by: sort).value
            XCTAssertEqual(rows(model), [1, 2])

            await model.open(1)
            XCTAssertEqual(rows(model), [1, 2], "reading a message changes nothing in the list")
            await choose(.archive, on: 2, in: model)
            XCTAssertEqual(rows(model), [1, 3], "\(sort)")
            XCTAssertEqual(model.list.searchTotal, 2)
            XCTAssertTrue(model.list.reachedEnd)
            XCTAssertEqual(model.list.selectedID, 1)

            await model.perform(.undo)
            XCTAssertFalse(rows(model).contains(3), "\(sort)")
            XCTAssertTrue(rows(model).contains(2), "\(sort)")
        }
    }

    /// The search cannot be read again: the rows stay as they are, without a word.
    func testASearchThatCannotBeReadAgain() async {
        let (service, model) = await makeApp()
        await model.open(2)
        service.failSearch(with: CocoaError(.fileReadUnknown))
        await model.perform(.trash)
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 3)
        XCTAssertNil(model.list.loadError)
        service.failSearch(with: nil)
        await model.perform(.trash)
        XCTAssertEqual(rows(model), [1, 4, 5], "the next read settles both")
    }

    /// The window read next begins where the results end once the deleted row is gone: none is left out.
    func testTheNextWindowAfterADeletedRow() async {
        let (_, model) = await makeApp(pageSize: 2)
        XCTAssertEqual(rows(model), [1, 2])
        await model.open(1)
        await model.perform(.trash)
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(rows(model), [2, 3, 4, 5])
    }

    /// Under `is:unread` an opened message stays listed though the search does
    /// not find it any more: the next window leaves none out for it.
    func testTheNextWindowAfterAnOpenedRow() async {
        let (_, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 2)
        await model.open(1)
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
    }

    /// The same with several opened, one of them the first and one the last row read.
    func testTheNextWindowAfterSeveralOpenedRows() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 1)
        for id in [UInt64(1), 2] {
            await model.open(id)
        }
        // Read elsewhere, without a word to the list.
        service.updateMessage(3) { $0.isRead = true }
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(Set(rows(model)).union([3]), [1, 2, 3, 4, 5])
        XCTAssertEqual(rows(model), rows(model).sorted())
    }

    /// Mail that arrived and ranks above what is loaded is there when the list says it is complete.
    func testTheEndWithNewArrivals() async {
        for arrived in [[7], [7, 8, 9]] as [[UInt64]] {
            let (service, model) = await makeApp(pageSize: 2)
            service.addMessages(arrived, to: 16, read: true)
            service.setSearchHits("mail", arrived + [1, 2, 3, 4, 5], in: .plain)
            while !model.list.reachedEnd {
                await model.list.loadMore()
            }
            XCTAssertEqual(rows(model), arrived + [1, 2, 3, 4, 5])
            XCTAssertEqual(model.list.searchTotal, UInt64(5 + arrived.count))
        }
    }

    /// The same when the order changed, so that a result went from below the
    /// loaded ones to above them, and when as many left as arrived.
    func testTheEndAfterTheOrderChanged() async {
        let (service, model) = await makeApp(pageSize: 2)
        service.setSearchHits("mail", [5, 1, 2, 3, 4], in: .plain)
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(rows(model).sorted(), [1, 2, 3, 4, 5])

        let (other, swapped) = await makeApp(pageSize: 2)
        other.addMessages([7], to: 16, read: true)
        other.setSearchHits("mail", [7, 2, 3, 4, 5], in: .plain)
        _ = try? other.trash(mailboxId: inbox, messageId: 1)
        while !swapped.list.reachedEnd {
            await swapped.list.loadMore()
        }
        XCTAssertEqual(rows(swapped), [7, 2, 3, 4, 5])
        XCTAssertEqual(swapped.list.searchTotal, 5)
    }

    /// A list that is longer than a window is held against the results once,
    /// at its end, and one that fits in a window not at all.
    func testHowOftenTheResultsAreRead() async {
        let (service, model) = await makeApp(pageSize: 2)
        var reads: Int = service.calls.count { $0 == "search" }
        await model.list.loadMore()
        XCTAssertEqual(service.calls.count { $0 == "search" }, reads + 1)
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(service.calls.count { $0 == "search" }, reads + 3)
        reads = service.calls.count { $0 == "search" }
        await model.list.loadMore()
        XCTAssertEqual(service.calls.count { $0 == "search" }, reads)

        let (small, fits) = await makeApp()
        XCTAssertTrue(fits.list.reachedEnd)
        XCTAssertEqual(small.calls.count { $0 == "search" }, 1)
    }

    /// A selected row that went elsewhere leaves the selection with the list, once all results
    /// are read. The open one stays: reading on does not close what is read.
    func testTheEndWithRowsThatWentElsewhere() async {
        let (service, model) = await makeApp(pageSize: 2)
        let more: [UInt64] = Array(11...20)
        service.addMessages(more, to: 16, read: true)
        service.setSearchHits("mail", [1, 2, 3, 4, 5] + more, in: .plain)
        await model.open(1)
        await model.open(2)
        await model.open(1)
        await model.startClick(2, .toggleSelection).value
        await model.startClick(3, .toggleSelection).value
        XCTAssertFalse(model.list.reachedEnd)
        XCTAssertEqual(model.list.multi.count, 3)
        let cursor: UInt64? = model.list.selectedID
        for id in [UInt64(1), 2, 3] {
            _ = try? service.trash(mailboxId: inbox, messageId: id)
        }
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(Set(rows(model)), Set([4, 5] + more + [cursor].compactMap { $0 }))
        XCTAssertEqual(model.list.multi.count, selected(model).count)
        XCTAssertEqual(model.list.selectedID, cursor)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [4, 5] + more)
        XCTAssertEqual(model.list.selectedID, 4)
    }

    // MARK: Select All

    /// The rows that are selected.
    ///
    /// - Parameter model: The app.
    /// - Returns: Their ids, in order.
    private func selected(_ model: AppModel) -> [UInt64] {
        model.list.selectedRows.map(\.id)
    }

    /// The search could not be read after a delete, so the deleted row is
    /// still listed: Select All reads it again first, and takes the row out.
    func testSelectAllAfterAFailedRead() async {
        let (service, model) = await makeApp(pageSize: 2)
        service.failSearch(with: CocoaError(.fileReadUnknown))
        await choose(.trash, on: 1, in: model)
        XCTAssertEqual(rows(model), [1, 2])
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [], "it still cannot be read")
        service.failSearch(with: nil)
        await model.perform(.selectAll)
        XCTAssertEqual(service.ids(in: inbox), [2, 3, 4, 5])
        XCTAssertEqual(selected(model), [2, 3, 4, 5])
        XCTAssertEqual(rows(model), [2, 3, 4, 5])
        XCTAssertEqual(model.list.searchTotal, 4)
    }

    /// The same when every row was loaded before: the end of the list is no reason not to look.
    func testSelectAllAfterAFailedReadAtTheEnd() async {
        let (service, model) = await makeApp()
        XCTAssertTrue(model.list.reachedEnd)
        service.failSearch(with: CocoaError(.fileReadUnknown))
        await model.open(1)
        await model.perform(.trash)
        await model.open(1)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [])
        service.failSearch(with: nil)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [2, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 2, "the open one left")
    }

    /// An archived row whose read failed is still found: it is selected as it is now.
    func testSelectAllWithAnArchivedRow() async {
        let (service, model) = await makeApp(pageSize: 2)
        service.failSearch(with: CocoaError(.fileReadUnknown))
        await choose(.archive, on: 1, in: model)
        XCTAssertEqual(model.list.rows[0].mailboxId, inbox)
        service.failSearch(with: nil)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [1, 2, 3, 4, 5])
        XCTAssertNil(model.list.rows[0].mailboxId, "not to be archived from the Inbox again")
    }

    /// A message that was only opened is where it was and listed: it is selected with the unread ones.
    func testSelectAllAfterOpeningARow() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 2)
        await model.open(1)
        XCTAssertEqual(service.message(1)?.isRead, true)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.searchTotal, 5, "with the one that stays though it is read")
    }

    /// Mail that arrived and ranks above what is loaded is selected too, once each.
    func testSelectAllWithNewArrivals() async {
        let (service, model) = await makeApp(pageSize: 2)
        service.addMessages([7, 8, 9, 10, 11], to: 16, read: true)
        service.setSearchHits("mail", [7, 8, 9, 10, 11, 1, 2, 3, 4, 5], in: .plain)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [7, 8, 9, 10, 11, 1, 2, 3, 4, 5])
    }

    /// The list could not be read after a move in a mail tab: nothing is
    /// selected until it can be, and then not the row that went.
    func testSelectAllAfterAFailedReload() async {
        let (service, model) = await makeApp()
        _ = try? service.trash(mailboxId: inbox, messageId: 1)
        service.failSearch(with: CocoaError(.fileReadUnknown))
        await model.refreshAfterChange()
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [])
        service.failSearch(with: nil)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [2, 3, 4, 5])
    }

    /// Mail that went elsewhere, and the list was not told yet: what the
    /// search does not find any more is not selected, and the cursor goes on from it.
    func testSelectAllAfterAMoveElsewhere() async {
        for pageSize in [2, MessageListModel.defaultPageSize] {
            let (service, model) = await makeApp(pageSize: pageSize)
            await model.open(1)
            _ = try? service.trash(mailboxId: inbox, messageId: 1)
            await model.perform(.selectAll)
            XCTAssertEqual(selected(model), [2, 3, 4, 5], "\(pageSize)")
            XCTAssertEqual(rows(model), [2, 3, 4, 5], "\(pageSize)")
            XCTAssertEqual(model.list.searchTotal, 4, "\(pageSize)")
            XCTAssertEqual(model.list.selectedID, 2, "\(pageSize)")
            await model.perform(.archive)
            XCTAssertEqual(service.ids(in: inbox), [], "\(pageSize)")
            XCTAssertNil(model.notice, "\(pageSize)")
        }
    }

    /// Opened under `is:unread` and then moved elsewhere: it is not where it was, so it is not selected.
    func testSelectAllAfterAnOpenedRowMovedElsewhere() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 2)
        await model.open(1)
        await model.open(2)
        _ = try? service.archive(mailboxId: inbox, messageId: 1)
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [2, 3, 4, 5])
        XCTAssertEqual(model.list.searchTotal, 4)
        XCTAssertEqual(model.list.selectedID, 2)
    }

    /// Opened under `is:unread` and then taken out of one of its folders
    /// elsewhere, or put into one more: it stays only while it is exactly where the row says.
    func testSelectAllAfterALabelChangedElsewhere() async throws {
        for isTakenOff in [true, false] {
            let (service, model) = await makeApp(searching: "other", unread: [1, 2, 3, 4, 5], pageSize: 2)
            service.addCopy(of: isTakenOff ? 1 : 3, in: folder)
            await search("mail is:unread", in: model)
            await model.open(1)
            await model.open(2)
            let thread: Int64 = try XCTUnwrap(service.message(1)?.threadId)
            _ = isTakenOff
                ? try service.removeThreadLabel(threadId: thread, labelId: folder)
                : try service.addThreadLabel(mailboxId: inbox, threadId: thread, labelId: folder)
            XCTAssertEqual(service.ids(in: folder).contains(1), !isTakenOff)
            XCTAssertTrue(service.ids(in: inbox).contains(1), "it stays in the Inbox")
            await model.perform(.selectAll)
            XCTAssertEqual(selected(model), [2, 3, 4, 5], "taken off: \(isTakenOff)")
        }
    }

    /// Read elsewhere, not here: only what was opened in this list stays without being found.
    func testSelectAllAfterReadingElsewhere() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 2)
        await model.open(2)
        service.updateMessage(1) { $0.isRead = true }
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [2, 3, 4, 5])
    }

    /// Marked here, and gone from the results for another reason: the mark
    /// does not keep it, whichever it is.
    func testSelectAllAfterAMarkThatIsNotWhyItIsGone() async {
        let elsewhere: [(name: String, change: (FakeMailService) -> Void)] = [
            ("a copy in Trash", { $0.addCopy(of: 1, in: 15) }),
            ("moved to Trash", { $0.putFirst(1, in: 15) }),
            ("read", { $0.updateMessage(1) { $0.isRead = true } }),
        ]
        for query in ["mail", "mail is:unread"] {
            for (name, change) in elsewhere where query == "mail is:unread" || name != "read" {
                let (service, model) = await makeApp(searching: query, unread: [1, 2, 3, 4, 5], pageSize: 2)
                await choose(.star, on: 1, in: model)
                XCTAssertEqual(service.message(1)?.isStarred, true, "\(query), \(name)")
                change(service)
                await model.perform(.selectAll)
                XCTAssertEqual(selected(model), [2, 3, 4, 5], "\(query), \(name)")
                XCTAssertEqual(rows(model), [2, 3, 4, 5], "\(query), \(name)")
            }
        }
    }

    /// Marked here so that the search does not find it any more: it stays,
    /// until the message is changed or moved elsewhere.
    func testSelectAllAfterAMarkThatIsWhyItIsGone() async {
        let marks: [(query: String, item: RowMenuItem, isStarred: Bool)] = [
            ("mail is:unread", .markRead, false),
            ("mail is:starred", .unstar, true),
            ("mail -is:starred", .star, false),
        ]
        for (query, item, isStarred) in marks {
            for isMoved in [false, true] {
                let name: String = "\(query), moved: \(isMoved)"
                let (service, model) = await makeApp(searching: "other", unread: [1, 2, 3, 4, 5], pageSize: 2)
                for id in UInt64(1)...5 {
                    service.updateMessage(id) { $0.isStarred = isStarred }
                }
                service.setSearchHits("mail is:starred", [1, 2, 3, 4, 5], in: FakeSearchScope(isStarred: true))
                service.setSearchHits("mail -is:starred", [1, 2, 3, 4, 5], in: FakeSearchScope(isStarred: false))
                await search(query, in: model)
                await choose(item, on: 1, in: model)
                if isMoved {
                    service.putFirst(1, in: folder)
                }
                await model.perform(.selectAll)
                XCTAssertEqual(selected(model), isMoved ? [2, 3, 4, 5] : [1, 2, 3, 4, 5], name)
                // The mark is still why, however often it is asked.
                await model.perform(.selectAll)
                XCTAssertEqual(selected(model), isMoved ? [2, 3, 4, 5] : [1, 2, 3, 4, 5], name)
            }
        }
    }

    /// Opened under `is:unread`, it stays when it gets a star elsewhere,
    /// which has nothing to do with it.
    func testSelectAllAfterAnOpenedRowIsStarredElsewhere() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 2)
        await model.open(1)
        await model.open(2)
        service.updateMessage(1) { $0.isStarred = true }
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [1, 2, 3, 4, 5])
    }

    /// Rows that stay without being found show what they are now too: Star on
    /// messages that are all starred by then takes the stars away.
    func testStarAfterAllWereStarredElsewhere() async {
        let (service, model) = await makeApp(searching: "mail is:unread", unread: [1, 2, 3, 4, 5], pageSize: 2)
        await model.open(1)
        await model.open(2)
        for id: UInt64 in 1...5 {
            service.updateMessage(id) { $0.isStarred = true }
        }
        await model.perform(.selectAll)
        XCTAssertEqual(selected(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows.filter { !$0.isStarred }.map(\.id), [])
        XCTAssertEqual(model.list.rows.filter(\.isRead).map(\.id), [1, 2])
        await model.perform(.toggleStar)
        XCTAssertEqual((1...5).filter { service.message($0)?.isStarred == true }, [])
    }

    /// The open message's button says what the command does: both go by the
    /// flags the list just read, for Select All and for reading on.
    func testTheOpenMessageShowsTheStarItGotElsewhere() async {
        for selectsAll in [true, false] {
            let (service, model) = await makeApp(
                searching: selectsAll ? "mail is:unread" : "mail", unread: [1], pageSize: 1)
            await model.open(1)
            XCTAssertEqual(model.list.reachedEnd, selectsAll)
            service.updateMessage(1) { $0.isStarred = true }
            if selectsAll {
                await model.perform(.selectAll)
                XCTAssertEqual(selected(model), [1])
            } else {
                while !model.list.reachedEnd {
                    await model.rowAppeared(model.list.rows.last?.id ?? 0)
                }
            }
            XCTAssertEqual(model.actionRow?.isStarred, true, "select all: \(selectsAll)")
            XCTAssertEqual(model.reader.state.row?.isStarred, true, "select all: \(selectsAll)")
            XCTAssertEqual(model.reader.state.messages.first { $0.id == 1 }?.message.isStarred, true)
            await model.perform(.toggleStar)
            XCTAssertEqual(service.message(1)?.isStarred, false)
            XCTAssertEqual(model.reader.state.row?.isStarred, false)
        }
    }

    /// Two moves right after each other: the second is noted while the search
    /// is asked about the first. That answer says nothing about the second
    /// message, which is still found and stays.
    func testAMoveWhileTheSearchIsAskedAboutAnother() async throws {
        let (service, model) = await makeApp()
        let second: MessageRow = try XCTUnwrap(model.list.rows.first { $0.id == 2 })
        service.callHold.holdNext()
        let asking: Task<CursorLoss?, Never> = Task { await model.list.settle([1]) }
        try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
        model.list.noteMoved([2], with: [second], by: [77])
        service.callHold.cancel()
        _ = await asking.value
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5])
        _ = await model.list.settle([2])
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertFalse(model.list.mayListMovedMail)
    }

    /// Mail that went to another folder and is still found: Select All takes
    /// it as it is now, so that the next command reaches it there.
    func testSelectAllAfterAMoveToAnotherFolder() async {
        for (command, destination) in [(MailCommand.trash, 15), (.archive, 16)] as [(MailCommand, Int64)] {
            for pageSize in [2, MessageListModel.defaultPageSize] {
                let name: String = "\(command), \(pageSize)"
                let (service, model) = await makeApp(pageSize: pageSize)
                await model.open(2)
                service.putFirst(1, in: folder)
                await model.perform(.selectAll)
                XCTAssertEqual(selected(model), [1, 2, 3, 4, 5], name)
                XCTAssertEqual(model.list.rows.map(\.mailboxId), [folder, inbox, inbox, inbox, inbox], name)
                XCTAssertEqual(model.list.selectedID, 2, name)
                XCTAssertFalse(model.list.rows[0].snippet.isEmpty, name)
                await model.perform(command)
                XCTAssertEqual(service.ids(in: inbox), [], name)
                XCTAssertEqual(service.ids(in: folder), [], name)
                XCTAssertNil(model.notice, name)
                for id in UInt64(1)...5 {
                    XCTAssertEqual(service.places(of: id), [destination], "\(name), \(id)")
                }
            }
        }
    }

    /// Reading on takes the rows it reads again as they are now, where they
    /// are listed. What is selected stays so.
    func testReadingOnAfterAMoveToAnotherFolder() async {
        let (service, model) = await makeApp(pageSize: 2)
        await model.open(2)
        XCTAssertEqual(rows(model), [1, 2, 3, 4])
        XCTAssertFalse(model.list.reachedEnd)
        for id in [UInt64(1), 4] {
            service.putFirst(id, in: folder)
        }
        service.updateMessage(3) { $0.isStarred = true }
        await model.list.loadMore()
        XCTAssertEqual(rows(model), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows.map(\.mailboxId), [folder, inbox, inbox, folder, inbox])
        XCTAssertEqual(model.list.rows.map(\.isStarred), [false, false, true, false, false])
        XCTAssertEqual(model.list.selectedID, 2)
        await choose(.trash, on: 1, in: model)
        XCTAssertEqual(service.ids(in: folder), [4])
        XCTAssertEqual(rows(model), [2, 3, 4, 5])
    }

    /// Opening a message marks it read in the list at once: a read that was
    /// made before the store knew it does not take that back.
    func testReadingOnWhileAMessageIsMarkedRead() async {
        let (service, model) = await makeApp(unread: [1, 2, 3, 4, 5], pageSize: 2)
        model.list.setChildrenRead([1], read: true, isStored: false)
        model.list.update(1) { $0.isRead = true }
        while !model.list.reachedEnd {
            await model.list.loadMore()
        }
        XCTAssertEqual(model.list.rows.map(\.isRead), [true, false, false, false, false])
        service.updateMessage(1) { $0.isRead = true }
        model.list.readIsStored([1])
        await model.perform(.selectAll)
        XCTAssertEqual(model.list.rows.map(\.isRead), [true, false, false, false, false])
        service.updateMessage(1) { $0.isRead = false }
        await model.perform(.selectAll)
        XCTAssertEqual(model.list.rows.map(\.isRead), [false, false, false, false, false], "marked unread elsewhere")
    }

    // MARK: Meanwhile

    /// Another list is chosen before the search is read again: it stays as it is.
    func testAnotherListChosenMeanwhile() async {
        let (_, model) = await makeApp()
        await model.open(2)
        let archiving: Task<Void, Never> = model.start(.archive)
        await model.selectMailbox(inbox)
        await archiving.value
        XCTAssertEqual(model.list.source, .mailbox(id: inbox))
        XCTAssertEqual(rows(model), [1, 3, 4])
        XCTAssertNil(model.list.selectedID)
    }

    /// A mailbox and a smart mailbox lose the row at once, without being read again.
    func testMailboxesAreUnchanged() async {
        let (service, model) = await makeApp()
        for selection in [SidebarSelection.mailbox(id: inbox), .smart(.allInboxes)] {
            await model.select(selection)
            await model.open(2)
            let reads: Int = service.calls.count { $0.hasSuffix("Conversations") || $0 == "search" }
            await model.perform(.archive)
            XCTAssertEqual(rows(model), [1, 3, 4])
            XCTAssertEqual(model.list.selectedID, 3)
            XCTAssertEqual(service.calls.count { $0.hasSuffix("Conversations") || $0 == "search" }, reads)
            await model.perform(.undo)
            XCTAssertEqual(rows(model), [1, 2, 3, 4])
        }
    }
}
