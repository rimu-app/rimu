import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Gmail labels through the app model: the Label picker (`l`), adding and
/// removing with one undo, the thread header's chips, creating a label or
/// folder from a picker, and both pickers in a mail tab.
@MainActor
final class LabelFlowTests: XCTestCase {
    /// A Gmail account (inbox 10 with conversations 1…4, All Mail 11, labels
    /// 12 "Clients", 13 "Clients/Acme", 14 "Invoices", Trash 15) and an IMAP
    /// account (inbox 20 with conversation 6, folder 21 "Projects").
    ///
    /// - Returns: The fake and the model, showing Gmail's inbox with conversation 1 open.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "[Gmail]/All Mail", kind: .all)
        service.addMailbox(id: 12, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 14, accountID: 1, name: "Invoices", kind: .folder)
        service.addMailbox(id: 15, accountID: 1, name: "[Gmail]/Trash", kind: .trash)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Projects", kind: .folder)
        service.addMessages([1, 2, 3, 4], to: 10)
        service.addMessages([6], to: 20)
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

    /// Prompts, the footer's word for Enter and the create row's rule.
    func testPickerWording() {
        XCTAssertEqual(MovePicker.labelPrompt(count: 1), "Label 1 conversation…")
        XCTAssertEqual(MovePicker.labelPrompt(count: 3), "Label 3 conversations…")
        XCTAssertEqual(MovePicker.nameToCreate(query: " Tax ", matches: 0), "Tax")
        XCTAssertNil(MovePicker.nameToCreate(query: "Tax", matches: 1), "something matches")
        XCTAssertNil(MovePicker.nameToCreate(query: "  ", matches: 0), "nothing typed")
        XCTAssertEqual(BulkAction.addLabel(name: "Invoices").label(count: 1), "Added Invoices")
        XCTAssertEqual(BulkAction.addLabel(name: "Invoices").label(count: 3), "Added Invoices to 3 conversations")
        XCTAssertEqual(BulkAction.removeLabel(name: "Invoices", leavesList: false).label(count: 1), "Removed Invoices")
        XCTAssertEqual(
            BulkAction.removeLabel(name: "Invoices", leavesList: true).label(count: 2), "Removed Invoices from 2 conversations")
        XCTAssertFalse(BulkAction.addLabel(name: "x").removesRows)
        XCTAssertFalse(BulkAction.removeLabel(name: "x", leavesList: false).removesRows)
        XCTAssertTrue(BulkAction.removeLabel(name: "x", leavesList: true).removesRows)
        XCTAssertEqual(KeyboardMap.command(characters: "l", hasCommandLikeModifier: false), .label)
    }

    /// `l` lists the account's labels only; Enter adds one, the conversation
    /// stays in the inbox, the header shows a chip, and undo takes it off.
    func testAddingALabel() async throws {
        let (service, model) = await makeApp()
        await model.perform(.label)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.purpose, .label)
        XCTAssertEqual(picker.prompt, "Label 1 conversation…")
        XCTAssertEqual(picker.results.map(\.title), ["Clients", "Clients / Acme", "Invoices"], "labels only")
        XCTAssertTrue(picker.checked.isEmpty)
        picker.query = "inv"
        XCTAssertEqual(picker.enterHint, "add")
        await model.choose(try XCTUnwrap(picker.choice))
        XCTAssertNil(model.movePicker)
        XCTAssertEqual(service.ids(in: 14), [1])
        XCTAssertTrue(service.ids(in: 10).contains(1), "still in the inbox")
        XCTAssertTrue(model.list.rows.contains { $0.id == 1 }, "and in the list")
        XCTAssertEqual(model.undo.offer?.label, "Added Invoices")

        let row: MessageRow = try XCTUnwrap(model.list.selectedRow)
        await model.loadLabels(for: row)
        XCTAssertEqual(model.labelChips(for: row), ["Invoices"])

        await model.undoFromBar()
        XCTAssertEqual(service.ids(in: 14), [])
        await model.loadLabels(for: row)
        XCTAssertEqual(model.labelChips(for: row), [])
    }

    /// A label every selected conversation has shows a check and Enter takes
    /// it off all of them; one only some have is added to the rest.
    func testTogglingOverASelection() async throws {
        let (service, model) = await makeApp()
        _ = try service.addThreadLabel(mailboxId: 10, threadId: try XCTUnwrap(model.list.rows.first { $0.id == 1 }).threadId, labelId: 12)
        _ = try service.addThreadLabel(mailboxId: 10, threadId: try XCTUnwrap(model.list.rows.first { $0.id == 2 }).threadId, labelId: 12)
        _ = try service.addThreadLabel(mailboxId: 10, threadId: try XCTUnwrap(model.list.rows.first { $0.id == 1 }).threadId, labelId: 14)
        await model.selectRange(to: 2)
        await model.perform(.label)
        var picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.prompt, "Label 2 conversations…")
        XCTAssertEqual(picker.checked, [12], "Invoices is on one of the two only")

        // Invoices: added to the one that lacks it.
        let invoices: MoveDestination = try XCTUnwrap(picker.destinations.first { $0.title == "Invoices" })
        await model.choose(.destination(invoices))
        XCTAssertEqual(Set(service.ids(in: 14)), [1, 2])
        XCTAssertEqual(model.undo.offer?.label, "Added Invoices to 2 conversations")

        // Clients: on both, so Enter removes it; both stay in the inbox.
        await model.perform(.label)
        picker = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.checked, [12, 14])
        picker.query = "clients"
        XCTAssertEqual(picker.selected?.title, "Clients")
        XCTAssertEqual(picker.enterHint, "remove")
        await model.choose(try XCTUnwrap(picker.choice))
        XCTAssertEqual(service.ids(in: 12), [])
        XCTAssertEqual(Set(service.ids(in: 10)), [1, 2, 3, 4])
        XCTAssertEqual(model.undo.offer?.label, "Removed Clients from 2 conversations")
        await model.undoFromBar()
        XCTAssertEqual(Set(service.ids(in: 12)), [1, 2])
    }

    /// Taking a label off in that label's own list makes the conversation leave it.
    func testRemovingTheShownLabel() async throws {
        let (service, model) = await makeApp()
        let threadID: Int64 = try XCTUnwrap(model.list.selectedRow).threadId
        _ = try service.addThreadLabel(mailboxId: 10, threadId: threadID, labelId: 14)
        await model.selectMailbox(14)
        await model.open(1)
        await model.perform(.label)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.checked, [14])
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.mailboxID == 14 })))
        XCTAssertTrue(model.list.rows.isEmpty, "gone from the label's list")
        XCTAssertTrue(service.ids(in: 10).contains(1), "but not from the inbox")
        await model.undoFromBar()
        XCTAssertEqual(model.list.rows.map(\.id), [1])
    }

    /// Labels are for Gmail: `l` does nothing elsewhere and says why.
    func testOtherAccountsHaveNoLabelPicker() async {
        let (_, model) = await makeApp()
        XCTAssertNil(model.unavailableReason(.label))
        await model.selectMailbox(20)
        await model.open(6)
        XCTAssertEqual(model.unavailableReason(.label), "Gmail only")
        await model.perform(.label)
        XCTAssertNil(model.movePicker)
        if let row = model.list.selectedRow {
            await model.loadLabels(for: row)
            XCTAssertEqual(model.labelChips(for: row), [])
        }
    }

    /// Text that matches no label offers to create it; Enter creates it on
    /// the server and adds it. A refusal shows a notice and changes nothing.
    func testCreatingALabel() async throws {
        let (service, model) = await makeApp()
        await model.perform(.label)
        var picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        picker.query = "Inv"
        XCTAssertNil(picker.createName, "Invoices matches")
        picker.query = "Tax"
        XCTAssertTrue(picker.results.isEmpty)
        XCTAssertEqual(picker.createName, "Tax")
        XCTAssertEqual(picker.choice, .create(name: "Tax"))
        XCTAssertEqual(picker.enterHint, "create")
        await model.choose(.create(name: "Tax"))
        XCTAssertNil(model.movePicker)
        XCTAssertEqual(service.createdMailboxes, ["Tax"])
        let created: MailboxInfo = try XCTUnwrap(model.sidebar.sections.first?.mailboxes.first { $0.name == "Tax" }, "in the sidebar")
        XCTAssertEqual(service.ids(in: created.id), [1])
        XCTAssertEqual(model.undo.offer?.label, "Added Tax")

        service.createMailboxError = RimuError.Invalid(message: "name not allowed")
        await model.perform(.label)
        picker = try XCTUnwrap(model.movePicker)
        await model.choose(.create(name: "Bad"))
        XCTAssertTrue(try XCTUnwrap(model.notice).hasPrefix("Create failed"))
        XCTAssertEqual(service.createdMailboxes, ["Tax"])
    }

    /// The Move picker creates a folder the same way and moves there.
    func testCreatingAFolderFromMove() async throws {
        let (service, model) = await makeApp()
        await model.selectMailbox(20)
        await model.open(6)
        await model.perform(.move)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.purpose, .move)
        picker.query = "Receipts 2026"
        XCTAssertEqual(picker.enterHint, "create")
        await model.choose(try XCTUnwrap(picker.choice))
        let created: MailboxInfo = try XCTUnwrap(
            model.sidebar.sections.first { $0.id == 2 }?.mailboxes.first { $0.name == "Receipts 2026" })
        XCTAssertEqual(service.ids(in: created.id), [6])
        XCTAssertEqual(service.ids(in: 20), [])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Receipts 2026")
    }

    /// In a mail tab `l` labels the tab's conversation and the tab stays;
    /// `v` moves it and the tab closes.
    func testPickersInAMailTab() async throws {
        let (service, model) = await makeApp()
        await model.openInNewTab(2)
        XCTAssertNotNil(model.tabs.active)
        await model.perform(.label)
        var picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.rows.map(\.id), [2])
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.title == "Invoices" })))
        XCTAssertEqual(service.ids(in: 14), [2])
        XCTAssertNotNil(model.tabs.active, "labelling keeps the tab")

        await model.perform(.move)
        picker = try XCTUnwrap(model.movePicker)
        XCTAssertEqual(picker.rows.map(\.id), [2])
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.title == "Clients" })))
        XCTAssertNil(model.tabs.active, "the moved conversation's tab closes")
        XCTAssertFalse(service.ids(in: 10).contains(2))
        XCTAssertTrue(service.ids(in: 12).contains(2))
        XCTAssertFalse(model.list.rows.contains { $0.id == 2 }, "and it left the mailbox tab's list")
        XCTAssertEqual(model.undo.offer?.label, "Moved to Clients")
    }
}
