import CoreGraphics
import XCTest

@testable import RimuCore
@testable import RimuUI

/// "Empty Trash…" and "Delete for Good…": what is asked, what is deleted, and Undo.
@MainActor
final class DeletionTests: XCTestCase {
    /// An account (1) with Inbox 10 (7) and Trash 11 (the conversation 1, 2,
    /// 3, then 4 and 5, all read) and another (2) with Inbox 20 and Trash 21
    /// (6); the unified Trash shows.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Trash", kind: .trash)
        service.addMessages([1, 2, 3, 4, 5], to: 11, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.addMessages([6], to: 21, read: true)
        service.addMessages([7, 8], to: 10, read: true)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.select(.smart(.trash))
        return (service, model)
    }

    // MARK: Wording

    /// The frames' texts, and their forms for one and for several.
    func testWording() {
        let en: Locale = Locale(identifier: "en_US")
        XCTAssertEqual(DeletionText.contents(messages: 1284, bytes: 412_000_000, locale: en), "1,284 messages · 412 MB")
        XCTAssertEqual(DeletionText.title(.trash, locale: en), "Empty the Trash?")
        XCTAssertEqual(
            DeletionText.body(.trash, messages: 1284, locale: en), "1,284 messages are deleted for good, on the server too.")
        XCTAssertEqual(DeletionText.body(.trash, messages: 1, locale: en), "1 message is deleted for good, on the server too.")
        XCTAssertEqual(DeletionText.confirm(.trash), "Empty Trash")
        XCTAssertEqual(DeletionText.title(.conversations(1), locale: en), "Delete this conversation for good?")
        XCTAssertEqual(
            DeletionText.body(.conversations(1), messages: 3, locale: en), "Its 3 messages are deleted on the server too.")
        XCTAssertEqual(
            DeletionText.body(.conversations(1), messages: 1, locale: en), "Its 1 message is deleted on the server too.")
        XCTAssertEqual(DeletionText.confirm(.conversations(1)), "Delete")
        XCTAssertEqual(DeletionText.title(.conversations(3), locale: en), "Delete 3 conversations for good?")
        XCTAssertEqual(
            DeletionText.body(.conversations(3), messages: 8, locale: en), "Their 8 messages are deleted on the server too.")
        XCTAssertEqual(DeletionText.title(.messages(1), locale: en), "Delete this message for good?")
        XCTAssertEqual(DeletionText.body(.messages(1), messages: 1, locale: en), "It is deleted on the server too.")
        XCTAssertEqual(DeletionText.title(.messages(2), locale: en), "Delete 2 messages for good?")
        XCTAssertEqual(DeletionText.body(.messages(2), messages: 2, locale: en), "2 messages are deleted on the server too.")
        XCTAssertEqual(DeletionText.done(.messages(1), messages: 1, locale: en), "Deleted")
        XCTAssertEqual(DeletionText.done(.messages(2), messages: 2, locale: en), "Deleted 2 messages")
        XCTAssertEqual(DeletionText.done(.trash, messages: 1284, locale: en), "Deleted 1,284 messages")
        XCTAssertEqual(DeletionText.done(.conversations(1), messages: 3, locale: en), "Deleted")
        XCTAssertEqual(DeletionText.done(.conversations(2), messages: 3, locale: en), "Deleted 2 conversations")
    }

    // MARK: Empty Trash

    /// The line over the list counts the shown Trash, off the main thread,
    /// and only there.
    func testContents() async {
        let (service, model) = await makeApp()
        XCTAssertEqual(model.shownTrash, .smart(.trash))
        await model.loadTrashContents()
        XCTAssertEqual(model.deletion.contents, TrashContents(scope: .smart(.trash), messages: 6, bytes: 6_000))
        await model.selectMailbox(21)
        await model.loadTrashContents()
        XCTAssertEqual(model.deletion.contents, TrashContents(scope: .mailboxes([21]), messages: 1, bytes: 1_000))
        XCTAssertFalse(service.batches.hasPlannedOnMainThread)
        let before: TrashContentsKey = model.trashContentsKey
        await model.selectMailbox(10)
        XCTAssertNil(model.shownTrash)
        XCTAssertNotEqual(model.trashContentsKey, before)
        await model.loadTrashContents()
        XCTAssertNil(model.deletion.contents)
    }

    /// The menu of a Trash row has "Empty Trash…", off while it is empty; no other mailbox has it.
    func testMenus() async {
        let (_, model) = await makeApp()
        XCTAssertEqual(
            model.smartMailboxMenuEntries(for: .trash), [.item(.markAllRead, enabled: true), .item(.emptyTrash, enabled: true)])
        XCTAssertEqual(model.smartMailboxMenuEntries(for: .spam), [.item(.markAllRead, enabled: true)])
        XCTAssertEqual(
            model.folderMenuEntries(for: .role(accountID: 1, mailboxID: 11)).prefix(2),
            [.item(.markAllRead, enabled: true), .item(.emptyTrash, enabled: true)])
        await model.askToEmptyTrash(.mailboxes([21]))
        await model.confirmDeletion(model.deletionRequest(in: model.mainWindow)!)
        XCTAssertEqual(
            model.folderMenuEntries(for: .role(accountID: 2, mailboxID: 21)).prefix(2),
            [.item(.markAllRead, enabled: true), .item(.emptyTrash, enabled: false)])
    }

    /// Emptying asks, deletes exactly what was counted (not what arrived
    /// meanwhile), shows the empty state, and one Undo brings all of it back.
    func testEmptyTrashDeletesWhatWasCounted() async throws {
        let (service, model) = await makeApp()
        await model.open(4)
        model.openSmartMailboxMenu(.trash, at: CGPoint(x: 80, y: 260))
        await model.chooseRowMenu(.emptyTrash)
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(request.title, "Empty the Trash?")
        XCTAssertEqual(request.body, "6 messages are deleted for good, on the server too.")
        XCTAssertEqual(request.confirmTitle, "Empty Trash")
        XCTAssertTrue(model.suspendsWindowShortcuts, "no key reaches the list behind the question")
        XCTAssertEqual(service.batches.deletions.count, 0, "nothing goes before the answer")

        service.addMessages([9], to: 11)
        await model.confirmDeletion(request)
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(service.batches.deletions.map(\.plan), [request.plan])
        XCTAssertEqual(service.batches.deletions.map(\.undoSeconds), [5])
        XCTAssertEqual(service.ids(in: 11), [9])
        XCTAssertEqual(service.ids(in: 21), [])
        XCTAssertEqual(model.list.rows.map(\.id), [9])
        XCTAssertNil(model.reader.state.row, "the open message is gone")
        XCTAssertEqual(model.undo.offer?.label, "Deleted 6 messages")
        XCTAssertEqual(Set(model.delivery.pending), [.actions(accountID: 1), .actions(accountID: 2)])

        await model.perform(.undo)
        XCTAssertEqual(service.batches.undoCalls.count, 1)
        XCTAssertEqual(service.undoAllCalls, [], "a batch's id goes to undoBatch only")
        XCTAssertEqual(Set(service.ids(in: 11)), [1, 2, 3, 4, 5, 9])
        XCTAssertEqual(service.ids(in: 21), [6])
        XCTAssertNil(model.notice)
    }

    /// One account's Trash alone; the list is empty afterwards.
    func testEmptyOneAccountsTrash() async throws {
        let (service, model) = await makeApp()
        await model.selectMailbox(21)
        let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.title == "Empty Trash…" })
        await model.startPaletteEntry(entry).value
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        XCTAssertEqual(service.ids(in: 21), [])
        XCTAssertEqual(service.ids(in: 11).count, 5)
        XCTAssertTrue(model.list.rows.isEmpty)
        XCTAssertEqual(model.undo.offer?.accountID, 2)
        await model.selectMailbox(10)
        XCTAssertFalse(model.paletteEntries().contains { $0.title == "Empty Trash…" })
    }

    // MARK: Delete for Good

    /// `#` in Trash asks; Esc and Return delete nothing; the red button
    /// deletes the whole conversation and opens the next one.
    func testDeleteCommandInTrashAsks() async throws {
        let (service, model) = await makeApp()
        let first: MessageRow = try XCTUnwrap(model.list.rows.first)
        XCTAssertEqual(first.threadId, 100)
        await model.open(first.id)
        XCTAssertEqual(model.currentTitle(of: .trash), "Delete for Good…")
        await model.perform(.trash)
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(request.title, "Delete this conversation for good?")
        XCTAssertEqual(request.body, "Its 3 messages are deleted on the server too.")
        XCTAssertTrue(model.handleDeletionKey(.run, in: model.mainWindow))
        XCTAssertNotNil(model.deletionRequest(in: model.mainWindow), "Return never deletes")
        XCTAssertTrue(model.handleDeletionKey(.close, in: model.mainWindow))
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        await model.confirmDeletion(request)
        XCTAssertEqual(service.batches.deletions.count, 0, "an answer to a closed question does nothing")

        await model.perform(.trash)
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        XCTAssertEqual(service.ids(in: 11), [4, 5])
        XCTAssertEqual(model.undo.offer?.label, "Deleted")
        XCTAssertEqual(model.list.selectedID, 4)
        XCTAssertEqual(model.reader.state.row?.id, 4)
        await model.undoFromBar()
        XCTAssertEqual(service.ids(in: 11), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.reader.state.row?.threadId, 100, "the conversation is open again")
    }

    /// Outside Trash the command still moves to Trash without asking.
    func testDeleteCommandElsewhereMoves() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(10)
        await model.open(7)
        XCTAssertEqual(model.currentTitle(of: .trash), "Move to Trash")
        await model.perform(.trash)
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(service.ids(in: 10), [8])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Trash")
    }

    /// A search result is one message: only that one is asked about and deleted.
    func testSearchResult() async throws {
        let (service, model) = await makeApp()
        service.setSearchHits("Subject", [1, 2])
        await model.applySearch("Subject")
        await model.open(2)
        await model.perform(.trash)
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(request.title, "Delete this message for good?")
        await model.confirmDeletion(request)
        XCTAssertEqual(service.ids(in: 11), [1, 3, 4, 5])
    }

    /// Several selected conversations are asked about together; in a mixed
    /// selection only those outside Trash are moved there.
    func testSelection() async throws {
        let (service, model) = await makeApp()
        await model.selectAllConversations()
        await model.perform(.trash)
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(request.title, "Delete 4 conversations for good?")
        XCTAssertEqual(request.body, "Their 6 messages are deleted on the server too.")
        await model.confirmDeletion(request)
        XCTAssertEqual(model.undo.offer?.label, "Deleted 4 conversations")
        XCTAssertTrue(model.list.rows.isEmpty)
        XCTAssertTrue(model.list.multi.isEmpty)
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 11).count, 5)

        let mixed: [MessageRow] = [try XCTUnwrap(service.message(4)), try XCTUnwrap(service.message(7))].enumerated()
            .map { index, row in
                var row: MessageRow = row
                row.mailboxId = index == 0 ? 11 : 10
                return row
            }
        await model.trashOrDelete(mixed, in: CommandPlace(tab: nil, source: model.list.source, window: model.mainWindow))
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(service.ids(in: 10), [8])
        XCTAssertEqual(service.ids(in: 11).count, 5, "mail in Trash stays")
    }

    /// The row's menu in Trash: "Delete for Good…" in place of Move to Trash, and no spam line.
    func testRowMenuInTrash() async throws {
        let (service, model) = await makeApp()
        model.openRowMenu(.conversation(4), at: .zero)
        let entries: [RowMenuEntry] = try XCTUnwrap(model.rowMenu?.entries)
        XCTAssertTrue(entries.contains(.item(.deleteForGood, enabled: true)))
        for item in [RowMenuItem.trash, .spam, .notSpam] {
            XCTAssertFalse(entries.contains { $0 == .item(item, enabled: true) || $0 == .item(item, enabled: false) })
        }
        XCTAssertEqual(RowMenuItem.deleteForGood.key, "#")
        XCTAssertEqual(RowMenuItem.deleteForGood.key(in: .appleMail), RowMenuItem.trash.key(in: .appleMail))
        await model.chooseRowMenu(.deleteForGood)
        XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.body, "Its 1 message is deleted on the server too.")
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        XCTAssertEqual(service.ids(in: 11), [1, 2, 3, 5])
        XCTAssertNil(model.reader.state.row, "a row that was not open opens nothing")
        XCTAssertTrue(model.rowAccessibilityActions(for: .conversation(5)).contains(.deleteForGood))
    }

    /// In a message window the question shows there, and the window closes with its conversation.
    func testMessageWindow() async throws {
        let (service, model) = await makeApp()
        await model.openInWindow(4)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        model.messageWindows.focus(window.id)
        await model.perform(.trash)
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        XCTAssertFalse(model.suspendsWindowShortcuts, "the main window is not dimmed")
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: .message(window.id)))
        await model.confirmDeletion(request)
        XCTAssertTrue(model.messageWindows.windows.isEmpty)
        XCTAssertEqual(service.ids(in: 11), [1, 2, 3, 5])
        XCTAssertFalse(model.list.rows.contains { $0.id == 4 })
    }

    // MARK: Limits

    /// Mail whose move the server has not confirmed is not counted; with
    /// nothing else there is no question but a notice.
    func testUnconfirmedMail() async throws {
        let (service, model) = await makeApp()
        service.batches.unconfirmed = [6]
        await model.askToEmptyTrash(.smart(.trash))
        XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.plan.messages, 5)
        model.cancelDeletion(in: model.mainWindow)
        await model.askToEmptyTrash(.mailboxes([21]))
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        XCTAssertEqual(model.notice, "Empty Trash failed: the server has not confirmed an earlier change yet")
    }

    /// A failure deletes nothing and says so; mail that is no Trash is never asked about.
    func testFailures() async throws {
        let (service, model) = await makeApp()
        await model.askToEmptyTrash(.mailboxes([10]))
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        await model.askToEmptyTrash(.smart(.trash))
        let request: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        service.batches.fail(with: RimuError.Invalid(message: "disk full"))
        await model.confirmDeletion(request)
        XCTAssertTrue(model.notice?.hasPrefix("Empty Trash failed: ") == true, model.notice ?? "no notice")
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.list.rows.count, 4)
    }

    /// Once the server has it, Undo says it is too late.
    func testUndoTooLate() async throws {
        let (service, model) = await makeApp()
        await model.askToEmptyTrash(.mailboxes([21]))
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: model.mainWindow)))
        service.batches.markSent()
        await model.undoFromBar()
        XCTAssertEqual(model.notice, "Too late to undo: the change already reached the server.")
        XCTAssertEqual(service.ids(in: 21), [])
    }

    /// A deletion leaves the undo history with its window, like a send.
    func testUndoExpires() {
        let offer: UndoOffer = UndoOffer(
            kind: .deletedForGood(batchID: 9, messageID: nil, accountIDs: [1]), label: "Deleted", accountID: 1)
        XCTAssertTrue(offer.isSend)
        var history: UndoHistory = UndoHistory()
        let start: Date = Date(timeIntervalSince1970: 0)
        history.push(offer, at: start, sendWindow: 5)
        XCTAssertNotNil(history.newest(now: start.addingTimeInterval(4)))
        XCTAssertNil(history.newest(now: start.addingTimeInterval(5)))
        XCTAssertTrue(UndoToastStyle.offersUndo(offer))
    }
}
