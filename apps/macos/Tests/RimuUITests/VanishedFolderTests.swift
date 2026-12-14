import CoreGraphics
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A folder that goes while the app holds it, deleted elsewhere and retired
/// by a sync (the fake drops it and the sidebar is loaded again), or given
/// to another folder under the same id: every open state lets go of it, and
/// nothing is ever shown or done for it through another folder.
@MainActor
final class VanishedFolderTests: XCTestCase {
    /// A Gmail account 1 (inbox 10 with conversations 1 and 2, All Mail 11,
    /// labels 12 "Clients", 13 "Clients/Acme", 14 "Receipts" with
    /// conversation 3, 15 "Lists/News" and 16 "Lists/Ads" under a parent
    /// that is not a label) and an IMAP account 2 (inbox 20, folder 21 "Projects").
    ///
    /// - Returns: The fake and the model, showing Gmail's inbox.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "[Gmail]/All Mail", kind: .all)
        service.addMailbox(id: 12, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 14, accountID: 1, name: "Receipts", kind: .folder)
        service.addMailbox(id: 15, accountID: 1, name: "Lists/News", kind: .folder)
        service.addMailbox(id: 16, accountID: 1, name: "Lists/Ads", kind: .folder)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Projects", kind: .folder)
        service.addMessages([1, 2], to: 10)
        service.addMessages([3], to: 14)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, model)
    }

    /// Drop a folder as a sync would and load the sidebar again.
    ///
    /// - Parameters:
    ///   - ids: The folders.
    ///   - service: The fake.
    ///   - model: The app model.
    private func vanish(_ ids: [Int64], from service: FakeMailService, in model: AppModel) async {
        for id in ids {
            service.removeMailbox(id: id)
        }
        await model.sidebar.load()
    }

    // MARK: Selection

    /// A selected folder that went shows the account's Inbox.
    func testSelectedFolderGoesToTheInbox() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        await vanish([14], from: service, in: model)
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
        XCTAssertEqual(model.list.source, .mailbox(id: 10))
    }

    /// A parent row whose labels all went shows the Inbox; one that keeps a
    /// label is read again without the label that went.
    func testLabelGroup() async {
        let (service, model) = await makeApp()
        await model.select(.labelGroup(accountID: 1, path: "Lists"))
        await vanish([15], from: service, in: model)
        XCTAssertEqual(model.sidebar.selection, .labelGroup(accountID: 1, path: "Lists"))
        XCTAssertEqual(model.list.source, .mailboxes(ids: [16]))

        await vanish([16], from: service, in: model)
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
    }

    /// The mailbox shown before a search is not returned to once it went.
    func testSelectionBeforeSearch() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        model.updateSearch("invoice")
        await model.searchTask?.value
        await vanish([14], from: service, in: model)
        await model.clearSearch()
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
    }

    /// When the open conversation came from a folder that went, the Inbox is shown.
    func testOpenConversationFromAFolderThatWent() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        await model.open(3)
        XCTAssertEqual(model.reader.state.row?.mailboxId, 14)
        await vanish([14], from: service, in: model)
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
        XCTAssertNil(model.reader.state.row)
    }

    /// An action on a row whose folder went, still held somewhere (a bulk
    /// action's rows), says so and calls nothing.
    func testActionThroughAFolderThatWent() async throws {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        let stale: MessageRow = try XCTUnwrap(model.list.rows.first)
        XCTAssertTrue(model.actionMailboxIsListed(stale))
        await vanish([14], from: service, in: model)
        XCTAssertFalse(model.actionMailboxIsListed(stale))
        let calls: Int = service.calls.count
        await model.runBulk(.archive, on: [stale])
        XCTAssertEqual(model.notice, "Archive failed: \(AppModel.noMailboxForActions)")
        XCTAssertFalse(service.calls.dropFirst(calls).contains("archiveThread"))
    }

    // MARK: Tabs and windows

    /// A conversation tab opened from a folder that went closes; a tab of
    /// other mail stays in front while the mailbox tab moves to the Inbox behind it.
    func testTabs() async throws {
        let (service, model) = await makeApp()
        await model.openInNewTab(1)
        let inboxTab: MailTab = try XCTUnwrap(model.tabs.active)
        await model.selectMailbox(14)
        await model.openInNewTab(3)
        XCTAssertEqual(model.tabs.tabs.count, 2)
        model.tabs.activate(inboxTab)

        await vanish([14], from: service, in: model)
        XCTAssertEqual(model.tabs.tabs.map(\.threadID), [inboxTab.threadID])
        XCTAssertTrue(model.tabs.active === inboxTab, "the shown tab stays in front")
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
    }

    // MARK: Menus, fields and dialogs

    /// The row menu of a folder that went closes; one of another folder stays.
    func testRowMenu() async {
        let (service, model) = await makeApp()
        model.openFolderMenu(.folder(accountID: 1, mailboxID: 14), at: .zero)
        XCTAssertNotNil(model.rowMenu)
        await vanish([12], from: service, in: model)
        XCTAssertNotNil(model.rowMenu, "another folder went")
        await vanish([14], from: service, in: model)
        XCTAssertNil(model.rowMenu)
    }

    /// The rename field of a folder that went closes, and Return then renames nothing.
    func testRenameField() async {
        let (service, model) = await makeApp()
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 14))
        XCTAssertEqual(model.folderEdit.renamedID, 14)
        await vanish([14], from: service, in: model)
        XCTAssertNil(model.folderEdit.edit)
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, [])
    }

    /// The name field of a new label inside a label that went closes.
    func testNewFieldInsideAFolderThatWent() async {
        let (service, model) = await makeApp()
        model.beginNewFolder(in: .folder(accountID: 1, mailboxID: 14))
        XCTAssertNotNil(model.folderEdit.newRow)
        await vanish([14], from: service, in: model)
        XCTAssertNil(model.folderEdit.edit)
    }

    /// The delete confirmation of a folder that went closes, and nothing is deleted.
    func testDeleteDialog() async {
        let (service, model) = await makeApp()
        await model.deleteFolder(.folder(accountID: 1, mailboxID: 14))
        XCTAssertNotNil(model.folderDelete, "it holds a conversation, so it asks")
        await vanish([14], from: service, in: model)
        XCTAssertNil(model.folderDelete)
        await model.confirmFolderDelete()
        XCTAssertEqual(service.folderCalls, [])
    }

    /// The Move picker drops a destination that went; a picker of
    /// conversations in a folder that went closes.
    func testMovePicker() async throws {
        let (service, model) = await makeApp()
        let row: MessageRow = try XCTUnwrap(model.list.rows.first)
        model.openMovePicker(for: [row])
        XCTAssertTrue(try XCTUnwrap(model.movePicker).destinations.contains { $0.mailboxID == 14 })
        await vanish([14], from: service, in: model)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        XCTAssertFalse(picker.destinations.contains { $0.mailboxID == 14 })
        XCTAssertTrue(picker.destinations.contains { $0.mailboxID == 12 })

        await model.selectMailbox(12)
        service.addMessages([4], to: 12)
        await model.selectMailbox(12)
        model.openMovePicker(for: [try XCTUnwrap(model.list.rows.first)])
        XCTAssertNotNil(model.movePicker)
        await vanish([12], from: service, in: model)
        XCTAssertNil(model.movePicker)
    }

    /// The command palette drops "Go to" entries of folders that went.
    func testPalette() async {
        let (service, model) = await makeApp()
        model.openPalette()
        XCTAssertTrue(model.palette.entries.contains { $0.action == .goTo(.mailbox(id: 14)) })
        await vanish([14], from: service, in: model)
        XCTAssertTrue(model.palette.isOpen)
        XCTAssertFalse(model.palette.entries.contains { $0.action == .goTo(.mailbox(id: 14)) })
        XCTAssertTrue(model.palette.entries.contains { $0.action == .goTo(.mailbox(id: 12)) })
    }

    /// The rule editor forgets a label that went: its menus no longer list
    /// it, an action that named it has none (Save is off), and its open menu closes.
    func testRuleEditor() async throws {
        let (service, model) = await makeApp()
        model.beginAddRule()
        let editor: RuleEditorModel = try XCTUnwrap(model.rules.editor)
        editor.setAccount(1)
        let action: UUID = try XCTUnwrap(editor.actions.first).id
        editor.setKind(.addLabel, of: action)
        editor.setMailbox(14, of: action)
        editor.toggleMenu(.mailbox(action))
        XCTAssertNotNil(editor.openMenu)

        await vanish([14], from: service, in: model)
        XCTAssertNil(editor.actions.first?.mailboxID)
        XCTAssertNil(editor.openMenu)
        XCTAssertFalse(try XCTUnwrap(editor.account).mailboxes.contains { $0.mailboxID == 14 })
        XCTAssertTrue(try XCTUnwrap(editor.account).mailboxes.contains { $0.mailboxID == 12 })
    }

    /// The remembered open state of a parent whose labels all went is forgotten.
    func testExpandedLabelsArePruned() async {
        let (service, model) = await makeApp()
        model.sidebar.toggleLabel("Clients", account: 1)
        model.sidebar.toggleLabel("Lists", account: 1)
        await vanish([15], from: service, in: model)
        XCTAssertTrue(model.sidebar.isLabelExpanded("Lists", account: 1), "Lists/Ads is still there")
        await vanish([12, 13, 16], from: service, in: model)
        XCTAssertFalse(model.sidebar.isLabelExpanded("Clients", account: 1))
        XCTAssertFalse(model.sidebar.isLabelExpanded("Lists", account: 1))
    }

    // MARK: Undo

    /// "Created" whose folder went leaves the bar and the history; undo then deletes nothing.
    func testUndoCreatedAfterTheFolderWent() async throws {
        let (service, model) = await makeApp()
        model.beginNewFolder(in: .folderList(accountID: 1))
        await model.commitFolderEdit()
        guard case .folderCreated(_, let created, _, _) = try XCTUnwrap(model.undo.offer).kind else {
            return XCTFail("no created offer")
        }
        await vanish([created], from: service, in: model)
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.undo.newest)
        let calls: [String] = service.folderCalls
        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls, calls)
    }

    /// "Renamed" whose folder went leaves the bar and the history.
    func testUndoRenamedAfterTheFolderWent() async {
        let (service, model) = await makeApp()
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 14))
        model.folderEdit.text = "Bills"
        await model.commitFolderEdit()
        XCTAssertEqual(model.undo.offer?.label, "Renamed to “Bills”")
        await vanish([14], from: service, in: model)
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.undo.newest)
    }

    /// "Deleted" whose parent went leaves the bar and the history, so it is
    /// never made again inside another folder.
    func testUndoDeletedAfterTheParentWent() async throws {
        let (service, model) = await makeApp()
        await model.deleteFolder(.folder(accountID: 1, mailboxID: 13))
        guard case .folderDeleted(let deleted) = try XCTUnwrap(model.undo.offer).kind else {
            return XCTFail("no deleted offer")
        }
        XCTAssertEqual(deleted.parentID, 12)
        await vanish([12], from: service, in: model)
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.undo.newest)
    }

    /// A removed rule that labels mail with a label that went leaves the
    /// history; other offers (a move) stay.
    func testUndoRuleRemovedAfterItsLabelWent() async throws {
        let (service, model) = await makeApp()
        let ruleID: Int64 = try service.createRule(
            draft: RuleDraftInfo(
                accountId: 1, name: "Receipts", enabled: true, mode: .all,
                conditions: [RuleConditionInfo(field: .subject, test: .contains, text: "receipt")],
                actions: [RuleActionInfo(kind: .addLabel, mailboxId: 14)]))
        await model.rules.load()
        await model.removeRule(ruleID)
        XCTAssertNotNil(model.undo.offer)
        await vanish([14], from: service, in: model)
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.undo.newest)
    }

    /// Undo of a rename refuses, with the usual toast, when the folder is no
    /// longer listed under the name it was given.
    func testUndoRenameRefusesAnotherFolder() async {
        let (service, model) = await makeApp()
        await model.undoFolderRenamed(accountID: 1, mailboxID: 14, path: "Bills", from: "Receipts", to: "Bills")
        XCTAssertEqual(service.folderCalls, [])
        XCTAssertEqual(model.errorToast?.message, "Rename failed: mailbox not found")
    }

    // MARK: An id given to another folder

    /// A folder that went and another that took its id in the same load:
    /// held state is dropped as for a folder that went, and the new folder
    /// is not selected, renamed or offered as the old one.
    func testIDReusedInOneLoad() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 14))
        service.removeMailbox(id: 14)
        service.addMailbox(id: 14, accountID: 1, name: "Taxes", kind: .folder)
        await model.sidebar.load()
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
        XCTAssertNil(model.folderEdit.edit)
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, [], "the new folder is never renamed through the old field")
    }

    /// The same id in another account is another folder too.
    func testIDReusedInAnotherAccount() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        service.removeMailbox(id: 14)
        service.addMailbox(id: 14, accountID: 2, name: "Receipts", kind: .folder)
        await model.sidebar.load()
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
    }

    /// An id that comes back in a later load, after the old folder was seen
    /// gone, finds nothing held for it.
    func testIDReusedInALaterLoad() async {
        let (service, model) = await makeApp()
        await model.selectMailbox(14)
        await vanish([14], from: service, in: model)
        service.addMailbox(id: 14, accountID: 1, name: "Taxes", kind: .folder)
        await model.sidebar.load()
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 10))
        XCTAssertNil(model.folderEdit.edit)
        XCTAssertNil(model.undo.offer)
    }

    // MARK: Renames made in the app

    /// A rename made in the app keeps its folder and those under it: the
    /// selection on a sublabel, its tab and the rename's own undo stay.
    func testRenameInTheAppIsNotAFolderGoing() async throws {
        let (service, model) = await makeApp()
        service.addMessages([5], to: 13)
        await model.selectMailbox(13)
        await model.openInNewTab(5)
        model.tabs.selectMailbox()
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 12))
        model.folderEdit.text = "Customers"
        await model.commitFolderEdit()
        XCTAssertEqual(model.sidebar.mailbox(id: 13)?.name, "Customers/Acme")
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 13))
        XCTAssertEqual(model.tabs.tabs.count, 1)
        XCTAssertEqual(model.undo.offer?.label, "Renamed to “Customers”")

        await model.undoFromBar()
        XCTAssertEqual(model.sidebar.mailbox(id: 13)?.name, "Clients/Acme")
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 13))
        XCTAssertEqual(model.tabs.tabs.count, 1)
    }
}
