import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Multiple selection through the app model: selecting, the reading pane
/// switching to the bulk view, bulk actions with one undo, Move, and keys.
@MainActor
final class SelectionFlowTests: XCTestCase {
    /// Two accounts: Work (inbox 10 with conversations 1…5, archive 11,
    /// labels 12 "Clients", 13 "Clients/Acme", 14 "Invoices", Trash 15) and
    /// Personal (inbox 20 with conversations 6, 7).
    ///
    /// - Returns: The fake and the model, showing Work's inbox.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 14, accountID: 1, name: "Invoices", kind: .folder)
        service.addMailbox(id: 15, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: 10)
        service.addMessages([6, 7], to: 20)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return (service, model)
    }

    /// ⌘-click, ⇧-click, x, ⇧j / ⇧k, ⌘A and Esc.
    func testSelecting() async {
        let (_, model) = await makeApp()
        await model.toggleSelection(3)
        XCTAssertEqual(model.list.multi.ordered(in: model.list.rows.map(\.id)), [1, 3])
        XCTAssertTrue(model.showsBulkView, "two selected: the bulk view")
        await model.toggleSelection(3)
        XCTAssertFalse(model.showsBulkView)
        model.clearSelection()
        await model.selectRange(to: 4)
        XCTAssertEqual(model.list.selectedRows.map(\.id), [1, 2, 3, 4])
        await model.perform(.clearSearch)
        XCTAssertTrue(model.list.multi.isEmpty, "Esc clears the selection")
        XCTAssertEqual(model.list.selectedID, 1, "and keeps the cursor")
        await model.perform(.extendSelectionDown)
        await model.perform(.extendSelectionDown)
        XCTAssertEqual(model.list.selectedRows.map(\.id), [1, 2, 3])
        XCTAssertEqual(model.list.selectedID, 3)
        await model.perform(.extendSelectionUp)
        XCTAssertEqual(model.list.selectedRows.map(\.id), [1, 2], "moving back shrinks")
        await model.perform(.next)
        XCTAssertTrue(model.list.multi.isEmpty, "plain j clears it")
        await model.perform(.toggleSelection)
        XCTAssertEqual(model.list.selectedRows.count, 1, "x toggles the cursor row")
        XCTAssertFalse(model.showsBulkView)
        await model.perform(.selectAll)
        XCTAssertEqual(model.list.selectedRows.count, 5)
        await model.activate(2)
        XCTAssertTrue(model.list.multi.isEmpty, "a plain click clears it")
    }

    /// The selection is of conversations; changing mailbox drops it; not in the Outbox.
    func testScope() async {
        let (_, model) = await makeApp()
        await model.selectRange(to: 3)
        await model.selectMailbox(20)
        XCTAssertTrue(model.list.multi.isEmpty)
        await model.select(.outbox)
        await model.perform(.selectAll)
        XCTAssertTrue(model.list.multi.isEmpty, "the Outbox takes no selection")
    }

    /// Archive over the selection: one undo for all, the wording, the cursor after.
    func testBulkArchiveAndUndo() async {
        let (service, model) = await makeApp()
        await model.selectRange(to: 3)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: 10), [4, 5])
        XCTAssertEqual(model.undo.offer?.label, "Archived 3 conversations")
        XCTAssertTrue(model.list.multi.isEmpty)
        XCTAssertEqual(model.list.selectedID, 4, "the cursor goes to the row after the last removed one")
        XCTAssertEqual(model.activity.entries.first?.text, "Archived 3 conversations")
        await model.perform(.undo)
        XCTAssertEqual(Set(service.ids(in: 10)), [1, 2, 3, 4, 5], "one undo reverses all")
        XCTAssertEqual(service.undoAllCalls.count, 1)
    }

    /// Delete, mark read / unread, star / unstar wording.
    func testBulkWordingInTheApp() async {
        let (_, model) = await makeApp()
        await model.selectRange(to: 2)
        await model.perform(.markUnread)
        XCTAssertEqual(model.undo.offer?.label, "Marked 2 as unread")
        XCTAssertEqual(model.bulkState.markTitle, "Mark read")
        await model.perform(.markRead)
        XCTAssertEqual(model.undo.offer?.label, "Marked 2 as read")
        XCTAssertEqual(model.bulkState.markTitle, "Mark unread")
        await model.perform(.toggleStar)
        XCTAssertEqual(model.undo.offer?.label, "Starred 2")
        XCTAssertEqual(model.bulkState.starTitle, "Unstar")
        await model.perform(.toggleStar)
        XCTAssertEqual(model.undo.offer?.label, "Unstarred 2")
        await model.perform(.trash)
        XCTAssertEqual(model.undo.offer?.label, "Moved 2 conversations to Trash")
    }

    /// Move: the picker's rows, filtering, Enter moves and the undo names the folder.
    func testMove() async throws {
        let (service, model) = await makeApp()
        await model.selectRange(to: 2)
        XCTAssertTrue(model.bulkState.moveEnabled)
        await model.perform(.move)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.prompt, "Move 2 conversations to…")
        XCTAssertEqual(picker.accountName, "Work")
        XCTAssertEqual(picker.results.map(\.title), ["Archive", "Clients", "Clients / Acme", "Invoices", "Trash"], "not the current Inbox")
        picker.query = "inv"
        let destination: MoveDestination = try XCTUnwrap(picker.selected)
        await model.choose(.destination(destination))
        XCTAssertNil(model.movePicker)
        XCTAssertEqual(service.ids(in: 14).sorted(), [1, 2])
        XCTAssertEqual(model.undo.offer?.label, "Moved 2 conversations to Invoices")
        await model.undoFromBar()
        XCTAssertEqual(Set(service.ids(in: 10)), [1, 2, 3, 4, 5])
    }

    /// One conversation: `v` opens the picker for it; wording is singular.
    func testSingleMove() async throws {
        let (service, model) = await makeApp()
        await model.perform(.move)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.prompt, "Move 1 conversation to…")
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.title == "Clients / Acme" })))
        XCTAssertEqual(service.ids(in: 13), [1])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Clients / Acme")
    }

    /// Across two accounts Move is disabled and `v` does nothing.
    func testMoveAcrossAccounts() async {
        let (_, model) = await makeApp()
        await model.select(.smart(.allInboxes))
        await model.open(model.list.rows.first?.id)
        await model.perform(.selectAll)
        XCTAssertFalse(model.bulkState.moveEnabled)
        await model.perform(.move)
        XCTAssertNil(model.movePicker)
    }
}
