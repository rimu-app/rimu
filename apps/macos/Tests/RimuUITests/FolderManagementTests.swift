import CoreGraphics
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Folder and label management through the app model (Figma "35 · Folder
/// management"): the sidebar menus, naming and renaming in place, deleting
/// at once or after the confirmation, the toasts and their undo, failures,
/// the remembered open state and the selection after a delete.
@MainActor
final class FolderManagementTests: XCTestCase {
    /// A Gmail account 1 (inbox 10 with conversations 1 and 2, All Mail 11,
    /// labels 12 "Clients", 13 "Clients/Acme", 14 "Receipts" with
    /// conversation 3) and an IMAP account 2 (inbox 20, Sent 22, folder 21
    /// "Projects", folder 23 "Projects/Old").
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
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Projects", kind: .folder)
        service.addMailbox(id: 22, accountID: 2, name: "Sent", kind: .sent)
        service.addMailbox(id: 23, accountID: 2, name: "Projects/Old", kind: .folder)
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

    /// The titles of the open menu's lines.
    ///
    /// - Parameter model: The app model.
    /// - Returns: The titles, `[]` without a menu.
    private func menuTitles(_ model: AppModel) -> [String] {
        (model.rowMenu?.entries ?? []).compactMap { entry in
            if case .item(let item, _) = entry {
                return item.title
            }
            return nil
        }
    }

    // MARK: Menus

    /// Each row kind opens its menu at the click and rings the row; an
    /// unknown row has none.
    func testMenusPerRow() async {
        let (_, model) = await makeApp()
        model.openFolderMenu(.folder(accountID: 1, mailboxID: 14), at: CGPoint(x: 86, y: 690))
        XCTAssertEqual(menuTitles(model), ["Mark All as Read", "New Label Inside…", "Rename", "Move…", "Delete…"])
        XCTAssertEqual(model.rowMenuRing, .folder(.folder(accountID: 1, mailboxID: 14)))
        XCTAssertEqual(model.rowMenu?.point, CGPoint(x: 86, y: 690))
        XCTAssertTrue(model.suspendsWindowShortcuts)

        model.openFolderMenu(.folder(accountID: 2, mailboxID: 21), at: .zero)
        XCTAssertEqual(menuTitles(model), ["Mark All as Read", "New Folder Inside…", "Rename", "Move…", "Delete…"])
        model.openFolderMenu(.role(accountID: 2, mailboxID: 22), at: .zero)
        XCTAssertEqual(menuTitles(model), ["Mark All as Read", "New Folder Inside…"])
        model.openFolderMenu(.folderList(accountID: 1), at: .zero)
        XCTAssertEqual(menuTitles(model), ["New Label…"])
        model.openFolderMenu(.account(2), at: .zero)
        XCTAssertEqual(menuTitles(model), ["New Folder…"])

        model.openFolderMenu(.role(accountID: 1, mailboxID: 10), at: .zero)
        XCTAssertEqual(menuTitles(model), ["Mark All as Read"], "Gmail's Inbox has no folder lines")
        model.openFolderMenu(.folder(accountID: 1, mailboxID: 10), at: .zero)
        XCTAssertNil(model.rowMenu, "the Inbox is not an ordinary label")
        model.openRowMenu(.folder(.account(1)), at: .zero)
        XCTAssertEqual(menuTitles(model), ["New Label…"], "openRowMenu hands sidebar rows on")
    }

    /// Every folder line is disabled while the account's live connection is
    /// down, with the reason and "Try Again" after them, and a disabled line
    /// does nothing; marking read needs no server.
    func testMenusAreDisabledOffline() async {
        let (service, model) = await makeApp()
        model.push.record(.pushDisconnected(accountId: 2, error: "timed out", retryIn: 40))
        XCTAssertFalse(model.canManageFolders(accountID: 2))
        XCTAssertTrue(model.canManageFolders(accountID: 1))
        model.openFolderMenu(.folder(accountID: 2, mailboxID: 21), at: .zero)
        XCTAssertEqual(
            model.rowMenu?.entries,
            [
                .item(.markAllRead, enabled: true), .separator, .item(.newFolderInside, enabled: false),
                .item(.renameFolder, enabled: false), .item(.moveFolder, enabled: false), .item(.deleteFolder, enabled: false),
                .separator,
                .reason("Folders can’t be changed while Personal is offline."), .item(.tryAgain, enabled: true),
            ])
        await model.chooseRowMenu(.deleteFolder)
        XCTAssertNotNil(model.rowMenu, "a disabled line does not close the menu")
        XCTAssertEqual(service.folderCalls, [])
        XCTAssertEqual(model.rowAccessibilityActions(for: .folder(.folder(accountID: 2, mailboxID: 21))), [.markAllRead, .tryAgain])
    }

    /// "Try Again" checks that account only, and its lines come back once its server answers.
    func testTryAgainChecksTheAccount() async {
        let (service, model) = await makeApp()
        service.failSync(with: RimuError.Network(message: "down"), for: 2)
        await model.syncNow()
        let before: [Int64] = service.syncedAccounts
        model.openFolderMenu(.folderList(accountID: 2), at: .zero)
        await model.chooseRowMenu(.tryAgain)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(Array(service.syncedAccounts.dropFirst(before.count)), [2])
        XCTAssertTrue(model.canManageFolders(accountID: 2))
    }

    /// A refused sign-in says so and opens the account's sign-in; so does an
    /// account whose servers were never set on this Mac.
    func testRefusedSignInOffersToSignInAgain() async {
        for isRefused: Bool in [true, false] {
            let (service, model) = await makeApp()
            if isRefused {
                service.failSync(with: RimuError.Login(message: "no"), for: 1)
                await model.syncNow()
            } else {
                service.setCanSync(false, for: 1)
                await model.sidebar.load()
            }
            model.openFolderMenu(.folderList(accountID: 1), at: .zero)
            XCTAssertEqual(
                model.rowMenu?.entries,
                [
                    .item(.newLabel, enabled: false), .separator,
                    .reason("Labels can’t be changed until you sign in to Work again."), .item(.signInAgain, enabled: true),
                ])
            await model.chooseRowMenu(.signInAgain)
            XCTAssertTrue(model.wantsOnboardingWindow)
            XCTAssertNotNil(model.onboarding)
        }
    }

    /// A sync round that could not reach one account's server disables that
    /// account's folder lines only, wherever the account is in the sidebar.
    func testOfflineSyncOfOneAccountLeavesTheOtherManageable() async {
        for (offline, online): (Int64, Int64) in [(1, 2), (2, 1)] {
            let (service, model) = await makeApp()
            service.failSync(with: RimuError.Network(message: "down"), for: offline)
            await model.syncNow()
            XCTAssertEqual(model.sync.failures, [offline: .offline])
            XCTAssertTrue(model.canManageFolders(accountID: online), "account \(offline) is offline, not \(online)")
            XCTAssertFalse(model.canManageFolders(accountID: offline))
        }
    }

    /// So does a delivery pass that could not reach one account's server.
    func testOfflineDeliveryOfOneAccountLeavesTheOtherManageable() async {
        for (offline, online): (Int64, Int64) in [(1, 2), (2, 1)] {
            let (service, model) = await makeApp()
            service.failDelivery(with: RimuError.Network(message: "down"), for: offline)
            await model.delivery.deliverAndWait([1, 2])
            XCTAssertEqual(model.delivery.offlineAccounts, [offline])
            XCTAssertTrue(model.canManageFolders(accountID: online), "account \(offline) is offline, not \(online)")
            XCTAssertFalse(model.canManageFolders(accountID: offline))
        }
    }

    /// With every account offline, no account's folders can be managed.
    func testNoAccountIsManageableWhenAllAreOffline() async {
        let (service, model) = await makeApp()
        for accountID: Int64 in [1, 2] {
            service.failSync(with: RimuError.Network(message: "down"), for: accountID)
        }
        await model.syncNow()
        XCTAssertFalse(model.canManageFolders(accountID: 1))
        XCTAssertFalse(model.canManageFolders(accountID: 2))
    }

    /// A picture's Outbox state stands for the connection of every account,
    /// in place of what delivery passes found.
    func testSnapshotOutboxStateDecidesForEveryAccount() async {
        let (service, model) = await makeApp()
        model.outbox.snapshot = (phases: [:], offline: true, messages: [:])
        XCTAssertFalse(model.canManageFolders(accountID: 1))
        XCTAssertFalse(model.canManageFolders(accountID: 2))
        service.failDelivery(with: RimuError.Network(message: "down"), for: 1)
        await model.delivery.deliverAndWait([1])
        model.outbox.snapshot = (phases: [:], offline: false, messages: [:])
        XCTAssertTrue(model.canManageFolders(accountID: 1))
    }

    /// The accessibility actions mirror the menu's enabled lines and act on the row.
    func testAccessibilityActions() async {
        let (_, model) = await makeApp()
        let row: RowMenuSubject = .folder(.folder(accountID: 1, mailboxID: 14))
        XCTAssertEqual(model.rowAccessibilityActions(for: row), [.markAllRead, .newLabelInside, .renameFolder, .moveFolder, .deleteFolder])
        XCTAssertEqual(model.rowAccessibilityActions(for: .folder(.role(accountID: 1, mailboxID: 10))), [.markAllRead])
        XCTAssertEqual(model.rowAccessibilityActions(for: .folder(.folderList(accountID: 2))), [.newFolder])
        await model.performRowAccessibilityAction(.renameFolder, on: row, at: .zero)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(model.folderEdit.renamedID, 14)
    }

    // MARK: Creating

    /// "New Label Inside…": the field opens under the parent, which opens
    /// with the account and its list; Return creates it inside, with Undo.
    func testCreatingInsideALabel() async throws {
        let (service, model) = await makeApp()
        model.sidebar.toggleFolderList(1)
        model.sidebar.toggleLabel("Clients", account: 1)
        model.openFolderMenu(.folder(accountID: 1, mailboxID: 12), at: .zero)
        await model.chooseRowMenu(.newLabelInside)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(model.folderEdit.text, "New Label")
        XCTAssertTrue(model.sidebar.isExpanded(1))
        XCTAssertTrue(model.sidebar.isFolderListExpanded(1))
        XCTAssertTrue(model.sidebar.isLabelExpanded("Clients", account: 1))
        XCTAssertTrue(model.suspendsWindowShortcuts, "the field owns Return and Esc")

        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, ["create 12 New Label"])
        XCTAssertNil(model.folderEdit.edit)
        let created: MailboxInfo = try XCTUnwrap(model.sidebar.sections[0].folders.first { $0.name == "Clients/New Label" })
        XCTAssertEqual(model.undo.offer?.label, "Label “New Label” created")
        XCTAssertTrue(UndoToastStyle.offersUndo(try XCTUnwrap(model.undo.offer)))

        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls.last, "delete \(created.id)")
        XCTAssertFalse(model.sidebar.sections[0].folders.contains { $0.id == created.id })
    }

    /// "New Folder…" on the account row creates at the top; inside a role
    /// folder it goes inside that mailbox.
    func testCreatingAtTheTopAndInsideAMailbox() async {
        let (service, model) = await makeApp()
        model.openFolderMenu(.account(2), at: .zero)
        await model.chooseRowMenu(.newFolder)
        XCTAssertNil(model.folderEdit.newRow?.parent)
        model.folderEdit.text = "Taxes"
        await model.commitFolderEdit()
        XCTAssertEqual(model.undo.offer?.label, "Folder “Taxes” created")

        model.openFolderMenu(.role(accountID: 2, mailboxID: 20), at: .zero)
        await model.chooseRowMenu(.newFolderInside)
        XCTAssertEqual(model.folderEdit.newRow?.parent, .role(mailboxID: 20))
        model.folderEdit.text = "Later"
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, ["create top Taxes", "create 20 Later"])
    }

    /// Esc and an empty name create nothing.
    func testCancellingCreatesNothing() async {
        let (service, model) = await makeApp()
        model.beginNewFolder(in: .folderList(accountID: 1))
        model.cancelFolderEdit()
        XCTAssertNil(model.folderEdit.edit)
        model.beginNewFolder(in: .folderList(accountID: 1))
        model.folderEdit.text = " "
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, [])
        XCTAssertNil(model.undo.offer)
        XCTAssertFalse(model.suspendsWindowShortcuts)
    }

    /// A refusal leaves the list as it was and says why.
    func testCreateFailure() async {
        let (service, model) = await makeApp()
        service.folderError = RimuError.Invalid(message: "the name is taken")
        let before: [MailboxInfo] = model.sidebar.sections[0].folders
        model.beginNewFolder(in: .folderList(accountID: 1))
        await model.commitFolderEdit()
        XCTAssertEqual(model.errorToast?.message, "Create failed: the name is taken")
        XCTAssertNil(model.errorToast?.action, "nothing to retry")
        XCTAssertEqual(model.sidebar.sections[0].folders, before)
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.folderEdit.edit)
    }

    // MARK: Renaming

    /// Rename keeps the id and the selection, moves the closed state of the
    /// label and its sublabels, reads saved searches again, and Undo renames back.
    func testRenaming() async throws {
        let (service, model) = await makeApp()
        model.sidebar.toggleLabel("Clients", account: 1)
        model.sidebar.toggleLabel("Clients/Acme", account: 1)
        await model.selectMailbox(12)
        model.openFolderMenu(.folder(accountID: 1, mailboxID: 12), at: .zero)
        await model.chooseRowMenu(.renameFolder)
        XCTAssertEqual(model.folderEdit.text, "Clients")
        model.folderEdit.text = "Customers"
        // Stored behind the model's back, as the core rewrites `in:Clients`.
        _ = try service.saveSearch(name: "Clients", query: "in:Customers", sort: .relevance)
        XCTAssertTrue(model.savedSearches.items.isEmpty)
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, ["rename 12 Customers"])
        XCTAssertEqual(model.sidebar.mailbox(id: 12)?.name, "Customers")
        XCTAssertEqual(model.sidebar.mailbox(id: 13)?.name, "Customers/Acme")
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 12))
        XCTAssertFalse(model.sidebar.isLabelExpanded("Customers", account: 1))
        XCTAssertFalse(model.sidebar.isLabelExpanded("Customers/Acme", account: 1))
        XCTAssertTrue(model.sidebar.isLabelExpanded("Clients", account: 1))
        XCTAssertEqual(model.undo.offer?.label, "Renamed to “Customers”")
        XCTAssertEqual(model.savedSearches.items.map(\.query), ["in:Customers"], "saved searches are read again")

        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls.last, "rename 12 Clients")
        XCTAssertEqual(model.sidebar.mailbox(id: 13)?.name, "Clients/Acme")
        XCTAssertFalse(model.sidebar.isLabelExpanded("Clients", account: 1))
        XCTAssertTrue(model.sidebar.isLabelExpanded("Customers", account: 1))
    }

    /// An unchanged name does nothing; a refusal keeps the old name and says why.
    func testRenameUnchangedAndFailure() async {
        let (service, model) = await makeApp()
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 14))
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, [])

        service.folderError = RimuError.Invalid(message: "a folder with this name exists")
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 14))
        model.folderEdit.text = "Clients"
        await model.commitFolderEdit()
        XCTAssertEqual(model.errorToast?.message, "Rename failed: a folder with this name exists")
        XCTAssertEqual(model.sidebar.mailbox(id: 14)?.name, "Receipts")
        XCTAssertNil(model.folderEdit.edit)
    }

    /// Only an ordinary folder can be renamed.
    func testRoleFoldersCannotBeRenamed() async {
        let (_, model) = await makeApp()
        model.beginRenameFolder(.role(accountID: 2, mailboxID: 20))
        XCTAssertNil(model.folderEdit.edit)
        await model.deleteFolder(.role(accountID: 2, mailboxID: 20))
        XCTAssertNil(model.folderDelete)
    }

    // MARK: Deleting

    /// An empty label goes at once with Undo, which makes it again in its place.
    func testDeletingAnEmptyLabel() async throws {
        let (service, model) = await makeApp()
        model.openFolderMenu(.folder(accountID: 1, mailboxID: 13), at: .zero)
        await model.chooseRowMenu(.deleteFolder)
        XCTAssertNil(model.folderDelete, "no confirmation")
        XCTAssertEqual(service.folderCalls, ["delete 13"])
        XCTAssertEqual(model.undo.offer?.label, "Label “Acme” deleted")
        XCTAssertTrue(UndoToastStyle.offersUndo(try XCTUnwrap(model.undo.offer)))
        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls.last, "create 12 Acme")
        XCTAssertTrue(model.sidebar.sections[0].folders.contains { $0.name == "Clients/Acme" })
    }

    /// Undo makes a folder again inside its parent also when its hierarchy
    /// has another delimiter than the account's first folder.
    func testUndoOfADeleteInAnotherHierarchy() async throws {
        let (service, model) = await makeApp()
        service.addMailbox(id: 24, accountID: 2, name: "Shared", kind: .folder, delimiter: ".")
        service.addMailbox(id: 25, accountID: 2, name: "Shared.Q1", kind: .folder, delimiter: ".")
        await model.sidebar.load()
        await model.deleteFolder(.folder(accountID: 2, mailboxID: 25))
        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls, ["delete 25", "create 24 Q1"])
    }

    /// A label with mail asks first; Cancel and Esc keep it, Return never
    /// deletes, Delete does, and the toast has no Undo.
    func testDeletingALabelWithMailAsksFirst() async throws {
        let (service, model) = await makeApp()
        await model.deleteFolder(.folder(accountID: 1, mailboxID: 14))
        let request: FolderDeleteRequest = try XCTUnwrap(model.folderDelete)
        XCTAssertEqual(request.title, "Delete the label “Receipts”?")
        XCTAssertEqual(request.body, "Its 1 conversation loses this label and stays in All Mail.")
        XCTAssertTrue(model.suspendsWindowShortcuts)

        XCTAssertTrue(model.handleFolderDeleteKey(.run), "Return is taken…")
        XCTAssertNotNil(model.folderDelete, "…and deletes nothing")
        XCTAssertFalse(model.handleFolderDeleteKey(.down))
        XCTAssertTrue(model.handleFolderDeleteKey(.close))
        XCTAssertNil(model.folderDelete, "Esc cancels")
        XCTAssertEqual(service.folderCalls, [])

        await model.deleteFolder(.folder(accountID: 1, mailboxID: 14))
        model.cancelFolderDelete()
        XCTAssertEqual(service.folderCalls, [])

        await model.deleteFolder(.folder(accountID: 1, mailboxID: 14))
        await model.confirmFolderDelete()
        XCTAssertNil(model.folderDelete)
        XCTAssertEqual(service.folderCalls, ["delete 14"])
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        XCTAssertEqual(offer.label, "Label “Receipts” deleted")
        XCTAssertFalse(UndoToastStyle.offersUndo(offer))
        XCTAssertNil(model.undo.newest, "not in the undo history")
    }

    /// A folder with a subfolder and rules names them in the confirmation.
    func testConfirmationWithSubfoldersAndRules() async throws {
        let (service, model) = await makeApp()
        service.deleteSummaries[21] = FolderDeleteSummary(conversations: 342, subfolders: ["Old"], rules: 2)
        await model.deleteFolder(.folder(accountID: 2, mailboxID: 21))
        let request: FolderDeleteRequest = try XCTUnwrap(model.folderDelete)
        XCTAssertEqual(request.title, "Delete the folder “Projects”?")
        XCTAssertEqual(
            request.body,
            "Its subfolder “Old” and 342 conversations are deleted from the server. This can’t be undone.\n\n"
                + "2 rules move mail to this folder. They stop working until you pick another folder.")
    }

    /// Deleting the selected folder's parent goes to the account's Inbox,
    /// drops the remembered closed state and closes tabs on it.
    func testDeletingTheSelectedFolderGoesToTheInbox() async throws {
        let (service, model) = await makeApp()
        model.sidebar.toggleLabel("Projects", account: 2)
        await model.selectMailbox(23)
        await model.deleteFolder(.folder(accountID: 2, mailboxID: 21))
        XCTAssertNotNil(model.folderDelete, "it has a subfolder")
        await model.confirmFolderDelete()
        XCTAssertEqual(service.folderCalls, ["delete 21"])
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 20))
        XCTAssertTrue(model.sidebar.isLabelExpanded("Projects", account: 2))
        XCTAssertNil(model.sidebar.mailbox(id: 23))
    }

    /// A selected parent that is not a label of its own goes too when the label under it is deleted from above.
    func testDeletingUnderASelectedGroup() async {
        let (_, model) = await makeApp()
        await model.select(.labelGroup(accountID: 2, path: "Projects"))
        await model.deleteFolder(.folder(accountID: 2, mailboxID: 21))
        await model.confirmFolderDelete()
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 20))
    }

    /// An empty label that got a sublabel with mail, or mail, while its delete
    /// waited is not deleted: the confirmation names what is in it now. Its
    /// Delete takes that, without Undo; its Cancel keeps all.
    func testAFolderFilledMeanwhileAsksFirst() async throws {
        for confirms in [true, false] {
            let (service, model) = await makeApp()
            service.beforeNextDelete = {
                service.addMailbox(id: 15, accountID: 1, name: "Clients/Acme/Bills", kind: .folder)
                service.addMessages([4, 5], to: 15)
            }
            model.openFolderMenu(.folder(accountID: 1, mailboxID: 13), at: .zero)
            await model.chooseRowMenu(.deleteFolder)
            let request: FolderDeleteRequest = try XCTUnwrap(model.folderDelete)
            XCTAssertEqual(request.title, "Delete the label “Acme”?")
            XCTAssertEqual(
                request.body,
                "Its 2 conversations lose this label and stay in All Mail. Its sublabel “Bills” is deleted too.")
            XCTAssertNotNil(model.sidebar.mailbox(id: 13), "nothing is deleted yet")
            XCTAssertNotNil(model.sidebar.mailbox(id: 15))
            XCTAssertNil(model.undo.offer)
            XCTAssertNil(model.errorToast)
            XCTAssertTrue(model.suspendsWindowShortcuts)
            if confirms {
                await model.confirmFolderDelete()
                XCTAssertNil(model.folderDelete)
                XCTAssertNil(model.sidebar.mailbox(id: 13))
                XCTAssertNil(model.sidebar.mailbox(id: 15))
                XCTAssertFalse(UndoToastStyle.offersUndo(try XCTUnwrap(model.undo.offer)))
                XCTAssertNil(model.undo.newest, "what was in it cannot be brought back")
            } else {
                model.cancelFolderDelete()
                XCTAssertEqual(service.folderCalls, ["delete 13"])
                XCTAssertNotNil(model.sidebar.mailbox(id: 15))
            }
        }
    }

    /// More than the confirmation said asks once more; mail that arrives in a
    /// label confirmed with mail does not.
    func testMoreThanWasConfirmed() async throws {
        let (service, model) = await makeApp()
        await model.deleteFolder(.folder(accountID: 1, mailboxID: 14))
        service.beforeNextDelete = { service.addMailbox(id: 15, accountID: 1, name: "Receipts/2026", kind: .folder) }
        await model.confirmFolderDelete()
        XCTAssertEqual(model.folderDelete?.summary.subfolders, ["2026"])
        XCTAssertNotNil(model.sidebar.mailbox(id: 14))

        service.beforeNextDelete = { service.addMessages([4], to: 14) }
        await model.confirmFolderDelete()
        XCTAssertNil(model.folderDelete)
        XCTAssertNil(model.sidebar.mailbox(id: 14))
    }

    /// A delete is asked with the summary the confirmation showed. Another
    /// mailbox in the place of the label asks once more, with its number.
    func testAnotherMailboxInTheLabelsPlaceAsksAgain() async throws {
        let (service, model) = await makeApp()
        service.uidValidities[14] = 5
        await model.deleteFolder(.folder(accountID: 1, mailboxID: 14))
        let asked: FolderDeleteSummary = try XCTUnwrap(model.folderDelete?.summary)
        XCTAssertEqual(asked.folders, [RimuUI.FolderToDelete(id: 14, uidValidity: 5)])

        service.beforeNextDelete = { service.uidValidities[14] = 99 }
        await model.confirmFolderDelete()
        XCTAssertEqual(service.deleteApprovals, [asked])
        let again: FolderDeleteSummary = try XCTUnwrap(model.folderDelete?.summary)
        XCTAssertEqual(again.folders, [RimuUI.FolderToDelete(id: 14, uidValidity: 99)])
        XCTAssertNotNil(model.sidebar.mailbox(id: 14))

        await model.confirmFolderDelete()
        XCTAssertEqual(service.deleteApprovals, [asked, again])
        XCTAssertNil(model.folderDelete)
        XCTAssertNil(model.sidebar.mailbox(id: 14))
    }

    /// The core gets back what it said a delete would take.
    func testASummaryCrossesTheBridgeUnchanged() {
        let core: MailboxDeleteSummary = MailboxDeleteSummary(
            folders: [RimuCore.FolderToDelete(id: 14, uidvalidity: 5), RimuCore.FolderToDelete(id: 15, uidvalidity: nil)],
            conversations: 3, subfolders: ["2026"], rules: 2)
        XCTAssertEqual(MailboxDeleteSummary(FolderDeleteSummary(core)), core)
    }

    /// A delete chosen with a click that is counted as a question on its way
    /// asks again as well, though that question is over.
    func testAClickedDeleteAsksAgain() async throws {
        let (service, model) = await makeApp()
        service.beforeNextDelete = { service.addMessages([4], to: 13) }
        await model.startAsking { _ in await model.deleteFolder(.folder(accountID: 1, mailboxID: 13)) }.value
        XCTAssertEqual(model.folderDelete?.summary.conversations, 1)
        XCTAssertNotNil(model.sidebar.mailbox(id: 13))
    }

    /// No question comes for a delete that found more when the window closed
    /// meanwhile, and a folder that went is reported as missing.
    func testNothingIsAskedWithoutAWindowOrAFolder() async throws {
        let (service, model) = await makeApp()
        // The window closes while the server works, then while the sidebar is read.
        let gate: HeldCall = HeldCall()
        service.beforeNextDelete = {
            service.addMessages([4], to: 13)
            gate.wait()
        }
        let working: Task<Void, Never> = Task { await model.deleteFolder(.folder(accountID: 1, mailboxID: 13)) }
        try await QuickReplyFixtures.waitUntil { gate.isWaiting }
        model.leaveQuestions(of: model.mainWindow)
        gate.release()
        await working.value
        XCTAssertNil(model.folderDelete)
        XCTAssertNotNil(model.sidebar.mailbox(id: 13))

        service.beforeNextDelete = {
            service.addMessages([5], to: 23)
            service.mailboxesHold.holdNext()
        }
        let reading: Task<Void, Never> = Task { await model.deleteFolder(.folder(accountID: 2, mailboxID: 23)) }
        try await QuickReplyFixtures.waitUntil { service.mailboxesHold.isHolding }
        model.leaveQuestions(of: model.mainWindow)
        service.mailboxesHold.cancel()
        await reading.value
        XCTAssertNil(model.folderDelete)
        XCTAssertNotNil(model.sidebar.mailbox(id: 23))

        let folders: [RimuUI.FolderToDelete] = [RimuUI.FolderToDelete(id: 23, uidValidity: 1)]
        service.deleteSummaries[23] = FolderDeleteSummary(folders: folders, conversations: 0, subfolders: [], rules: 0)
        service.beforeNextDelete = {
            service.deleteSummaries[23] = FolderDeleteSummary(folders: folders, conversations: 1, subfolders: [], rules: 0)
            service.removeMailbox(id: 23)
        }
        await model.deleteFolder(.folder(accountID: 2, mailboxID: 23))
        XCTAssertNil(model.folderDelete)
        XCTAssertEqual(model.errorToast?.message, "Delete failed: mailbox not found")
    }

    /// Undo of a new label with something in it by now keeps it and says so.
    func testUndoOfACreateKeepsWhatIsInIt() async throws {
        let (service, model) = await makeApp()
        model.beginNewFolder(in: .folder(accountID: 1, mailboxID: 12))
        await model.commitFolderEdit()
        let created: MailboxInfo = try XCTUnwrap(model.sidebar.sections[0].folders.first { $0.name == "Clients/New Label" })
        service.beforeNextDelete = { service.addMessages([4], to: created.id) }
        await model.undoFromBar()
        XCTAssertEqual(model.notice, AppModel.tooLateToUndo)
        XCTAssertNotNil(model.sidebar.mailbox(id: created.id))
        XCTAssertEqual(service.ids(in: created.id), [4])
        XCTAssertNil(model.folderDelete)
    }

    /// A refusal leaves the folder and says why.
    func testDeleteFailure() async {
        let (service, model) = await makeApp()
        service.folderError = RimuError.Network(message: "the server refused")
        await model.deleteFolder(.folder(accountID: 1, mailboxID: 13))
        XCTAssertEqual(model.errorToast?.message, "Delete failed: the server refused")
        XCTAssertNotNil(model.sidebar.mailbox(id: 13))
        XCTAssertNil(model.undo.offer)
    }

    // MARK: Remembered state

    /// Moving, revealing and forgetting the closed parents by path.
    func testClosedStateMoves() async {
        let (_, model) = await makeApp()
        for path: String in ["Clients", "Clients/Acme", "Clients/Acme/Q1"] {
            model.sidebar.toggleLabel(path, account: 1)
        }
        XCTAssertEqual(model.sidebar.collapsedLabels[1], ["Clients", "Clients/Acme", "Clients/Acme/Q1"])
        model.sidebar.moveCollapsedLabels(from: "Clients/Acme", to: "Clients/Acme Co", account: 1, delimiter: "/")
        XCTAssertEqual(model.sidebar.collapsedLabels[1], ["Clients", "Clients/Acme Co", "Clients/Acme Co/Q1"])
        model.sidebar.reveal(labelPath: "Clients/Acme Co", account: 1, delimiter: "/")
        XCTAssertEqual(model.sidebar.collapsedLabels[1], ["Clients/Acme Co/Q1"], "the parents open, what is under them stays")
        model.sidebar.forgetCollapsedLabels(under: "Clients/Acme Co", account: 1, delimiter: "/")
        XCTAssertNil(model.sidebar.collapsedLabels[1])
    }

    // MARK: The + button

    /// The + names a new folder at the top of the list; offline it opens
    /// the header's menu at its point, and closes it again.
    func testPlusButton() async {
        let (service, model) = await makeApp()
        model.pressNewFolder(accountID: 1, menuPoint: .zero)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(model.folderEdit.newRow?.accountID, 1)
        XCTAssertNil(model.folderEdit.newRow?.parent)
        model.folderEdit.text = "Taxes"
        await model.commitFolderEdit()
        XCTAssertEqual(service.folderCalls, ["create top Taxes"])

        model.push.record(.pushDisconnected(accountId: 2, error: "timed out", retryIn: 40))
        model.pressNewFolder(accountID: 2, menuPoint: CGPoint(x: 200, y: 300))
        XCTAssertNil(model.folderEdit.edit)
        XCTAssertEqual(model.rowMenuRing, .folder(.folderList(accountID: 2)))
        XCTAssertEqual(model.rowMenu?.point, CGPoint(x: 200, y: 300))
        XCTAssertEqual(menuTitles(model).first, "New Folder…")
        model.pressNewFolder(accountID: 2, menuPoint: .zero)
        XCTAssertNil(model.rowMenu)
    }

    /// The wording of the + and of a list without labels or folders.
    func testEmptyListAndPlusWording() {
        XCTAssertEqual(SidebarNewFolderButton.title(isLabel: true), "New Label")
        XCTAssertEqual(SidebarNewFolderButton.title(isLabel: false), "New Folder")
        XCTAssertEqual(SidebarNoFoldersRow.text(isLabel: true), "No labels yet")
        XCTAssertEqual(SidebarNoFoldersRow.text(isLabel: false), "No folders yet")
    }
}
