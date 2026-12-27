import CoreGraphics
import RimuCore
import XCTest

@testable import RimuUI

/// What a list row stands for when a command acts on it: the one message in
/// search results, the conversation in a mailbox, however the command is given.
@MainActor
final class RowScopeTests: XCTestCase {
    /// One account with Inbox 10 (the unread conversation 11, 12, 13, then
    /// 14), Trash 15 (the conversation 1, 2, 3, then 4 and 5), Archive 16
    /// and Spam 17. Searching "trash" finds 2 and 4, "inbox" finds 12 and 14.
    ///
    /// - Returns: The fake and the model, showing the Inbox.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 15, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 16, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 17, accountID: 1, name: "Spam", kind: .junk)
        service.addMessages([11, 12, 13, 14], to: 10)
        service.setThread([11, 12, 13], threadId: 200)
        service.addMessages([1, 2, 3, 4, 5], to: 15, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.setSearchHits("trash", [2, 4])
        service.setSearchHits("inbox", [12, 14])
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, model)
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

    /// Every list source says what its rows stand for, and a mail tab is a conversation over any list.
    func testScopeOfSources() async {
        XCTAssertEqual(ListSource.mailbox(id: 1).rowScope, .conversation)
        XCTAssertEqual(ListSource.mailboxes(ids: [1]).rowScope, .conversation)
        XCTAssertEqual(ListSource.smart(.trash).rowScope, .conversation)
        XCTAssertEqual(ListSource.search(query: "a").rowScope, .message)
        let (_, model) = await makeApp()
        await model.applySearch("inbox")
        XCTAssertEqual(model.commandTarget().place.scope, .message)
        await model.openInNewTab(12)
        XCTAssertEqual(model.commandTarget().place.scope, .conversation)
    }

    /// Delete for Good in the menu of a hit that is not the open one asks about and deletes that message alone.
    func testDeleteForGoodOnAnUnopenedHit() async throws {
        let (service, model) = await makeApp()
        await model.applySearch("trash")
        await model.open(4)
        await choose(.deleteForGood, on: 2, in: model)
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(request.title, "Delete this message for good?")
        XCTAssertEqual(request.plan.messages, 1)
        await model.confirmDeletion(request)
        XCTAssertEqual(service.ids(in: 15), [1, 3, 4, 5])
        XCTAssertEqual(model.reader.state.row?.id, 4, "the open message stays")
    }

    /// The same through the row's accessibility action, and on the open hit.
    func testDeleteForGoodByAccessibilityActionAndOnTheOpenHit() async throws {
        let (service, model) = await makeApp()
        await model.applySearch("trash")
        await model.performRowAccessibilityAction(.deleteForGood, on: .conversation(2), at: .zero)
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        XCTAssertEqual(service.ids(in: 15), [1, 3, 4, 5])
        await model.open(4)
        await choose(.deleteForGood, on: 4, in: model)
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        XCTAssertEqual(service.ids(in: 15), [1, 3, 5])
    }

    /// Several selected hits, by the key and by the menu: those messages, counted as messages.
    func testDeleteForGoodOnSelectedHits() async throws {
        let (service, model) = await makeApp()
        await model.applySearch("trash")
        await model.perform(.selectAll)
        await choose(.deleteForGood, on: 2, in: model)
        XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.plan.messages, 2)
        model.cancelDeletion(in: model.mainWindow)
        await model.perform(.trash)
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(request.title, "Delete 2 messages for good?")
        await model.confirmDeletion(request)
        XCTAssertEqual(service.ids(in: 15), [1, 3, 5])
        XCTAssertEqual(model.undo.offer?.label, "Deleted 2 messages")
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 15).sorted(), [1, 2, 3, 4, 5])
    }

    /// Archive, Trash and Spam on an unopened hit move its message only; one
    /// undo brings it back. An archived hit stays listed: the search still finds it.
    func testMovesOfAnUnopenedHit() async {
        for (item, listed) in [(RowMenuItem.archive, [UInt64(12), 14]), (.trash, [14]), (.spam, [14])] {
            let (service, model) = await makeApp()
            service.setSearchHits("inbox", [12, 14], in: .plain)
            await model.applySearch("inbox")
            await choose(item, on: 12, in: model)
            XCTAssertEqual(service.ids(in: 10), [11, 13, 14], "\(item)")
            XCTAssertEqual(model.list.rows.map(\.id), listed, "\(item)")
            await model.perform(.undo)
            XCTAssertEqual(service.ids(in: 10).sorted(), [11, 12, 13, 14], "\(item)")
        }
    }

    /// The keys over selected hits: archive and the read marks keep to the messages.
    func testKeysOnSelectedHits() async {
        let (service, model) = await makeApp()
        await model.applySearch("inbox")
        await model.perform(.selectAll)
        await model.perform(.markRead)
        XCTAssertEqual([11, 12, 13, 14].map { service.message($0)?.isRead }, [false, true, false, true])
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: 10), [11, 13])
        XCTAssertEqual(model.undo.offer?.label, "Archived 2 messages")
        XCTAssertEqual(model.activity.entries.first?.text, "Archived 2 messages")
    }

    /// The read marks on one hit: from the menu without opening it, and by
    /// the key on the open one, whose conversation shows the others as they were.
    func testReadMarksOfOneHit() async {
        let (service, model) = await makeApp()
        await model.applySearch("inbox")
        await choose(.markRead, on: 12, in: model)
        XCTAssertEqual([11, 12, 13].map { service.message($0)?.isRead }, [false, true, false])
        await model.open(12)
        await model.perform(.markUnread)
        await model.perform(.markRead)
        XCTAssertEqual([11, 12, 13].map { service.message($0)?.isRead }, [false, true, false])
        XCTAssertEqual(model.reader.state.messages.filter { $0.message.isRead }.map(\.id), [12], "the reader agrees")
    }

    /// The messages of the shown conversation that read as read.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Their ids.
    private func readMessages(in reader: ReaderModel) -> [UInt64] {
        reader.state.messages.filter(\.message.isRead).map(\.id).sorted()
    }

    /// The read marks on a hit that is not the open one but in its
    /// conversation: the open conversation, here and in a tab, shows that
    /// message as marked and the others as they were, also after Undo.
    func testReadMarksOfAHitInTheOpenConversation() async throws {
        let (service, model) = await makeApp()
        service.setSearchHits("both", [11, 12, 14])
        await model.applySearch("both")
        await model.openInNewTab(12)
        model.tabs.selectMailbox()
        await model.open(12)
        let tab: ReaderModel = try XCTUnwrap(model.tabs.tabs.first).reader
        XCTAssertEqual(tab.state.messages.count, 3)
        let before: [UInt64] = readMessages(in: model.reader)
        XCTAssertEqual(before, [12])
        await choose(.markRead, on: 11, in: model)
        XCTAssertEqual([11, 12, 13].map { service.message($0)?.isRead }, [true, true, false])
        XCTAssertEqual(readMessages(in: model.reader), [11, 12])
        XCTAssertEqual(readMessages(in: tab), [11, 12])
        XCTAssertEqual(model.reader.state.row?.id, 12, "the open message stays")
        await choose(.markUnread, on: 11, in: model)
        XCTAssertEqual(readMessages(in: model.reader), [12])
        await model.perform(.undo)
        XCTAssertEqual(readMessages(in: model.reader), [11, 12])
        await model.perform(.undo)
        XCTAssertEqual(readMessages(in: model.reader), [12])
        XCTAssertEqual([11, 12, 13].map { service.message($0)?.isRead }, [false, true, false])
    }

    /// The same for a selection of hits, by the key.
    func testReadMarksOfSelectedHitsInTheOpenConversation() async {
        let (service, model) = await makeApp()
        service.setSearchHits("both", [11, 12, 14])
        await model.applySearch("both")
        await model.open(12)
        await model.toggleSelection(11)
        await model.toggleSelection(14)
        await model.perform(.markRead)
        XCTAssertEqual([11, 12, 13, 14].map { service.message($0)?.isRead }, [true, true, false, true])
        XCTAssertEqual(readMessages(in: model.reader), [11, 12])
        await model.perform(.undo)
        XCTAssertEqual(readMessages(in: model.reader), [12])
        await model.perform(.markRead)
        await model.perform(.markUnread)
        XCTAssertEqual([11, 12, 13, 14].map { service.message($0)?.isRead }, [false, false, false, false])
        XCTAssertEqual(readMessages(in: model.reader), [])
    }

    /// In a mailbox the same commands take the whole conversation, opened or not, one or several.
    func testConversationsInAMailbox() async throws {
        let (service, model) = await makeApp()
        let conversation: UInt64 = try XCTUnwrap(model.list.rows.first { $0.threadId == 200 }?.id)
        await model.open(14)
        await choose(.markRead, on: conversation, in: model)
        XCTAssertEqual([11, 12, 13].map { service.message($0)?.isRead }, [true, true, true])
        await choose(.archive, on: conversation, in: model)
        XCTAssertEqual(service.ids(in: 10), [14])
        await model.selectMailbox(15)
        let trashed: UInt64 = try XCTUnwrap(model.list.rows.first { $0.threadId == 100 }?.id)
        await model.open(4)
        await choose(.deleteForGood, on: trashed, in: model)
        XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.title, "Delete this conversation for good?")
        XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.plan.messages, 3)
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        XCTAssertEqual(service.ids(in: 15), [4, 5])
    }
}
