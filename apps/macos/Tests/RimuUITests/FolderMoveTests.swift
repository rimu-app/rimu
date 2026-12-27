import CoreGraphics
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Moving a label or folder into another one or to the top level (Figma
/// "Folder levels"): the picker, the move with what follows it, its toast
/// and Undo, failures, and dragging rows in the sidebar.
@MainActor
final class FolderMoveTests: XCTestCase {
    /// The height of a row and of the 1 pt under it, in the drag tests' area.
    private static let step: CGFloat = 29

    /// A Gmail account 1 "Work" (inbox 10, labels 12 "Clients", 13
    /// "Clients/Acme", 14 "Clients/Acme/Contracts", 15 "Receipts", 16
    /// "Suppliers", 17 "Suppliers/Paid", 18 "Alarm/Notion", whose parent is no
    /// label) and an IMAP account 2 "Personal" with a "." delimiter (inbox
    /// 20, folders 21 "Projects", 22 "Projects.Old", 23 "Taxes").
    ///
    /// - Returns: The fake and the model, showing Gmail's inbox.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for (id, name) in [
            (12, "Clients"), (13, "Clients/Acme"), (14, "Clients/Acme/Contracts"), (15, "Receipts"), (16, "Suppliers"),
            (17, "Suppliers/Paid"), (18, "Alarm/Notion"),
        ] {
            service.addMailbox(id: Int64(id), accountID: 1, name: name, kind: .folder)
        }
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        for (id, name) in [(21, "Projects"), (22, "Projects.Old"), (23, "Taxes")] {
            service.addMailbox(id: Int64(id), accountID: 2, name: name, kind: .folder, delimiter: ".")
        }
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

    /// Open the picker for a folder through its menu.
    ///
    /// - Parameters:
    ///   - mailboxID: The folder.
    ///   - accountID: Its account.
    ///   - model: The app model.
    /// - Returns: The picker.
    private func openPicker(for mailboxID: Int64, in accountID: Int64 = 1, _ model: AppModel) async throws -> MovePickerModel {
        model.openFolderMenu(.folder(accountID: accountID, mailboxID: mailboxID), at: .zero)
        await model.chooseRowMenu(.moveFolder)
        XCTAssertNil(model.rowMenu)
        return try XCTUnwrap(model.movePicker)
    }

    /// The account's label paths as the sidebar draws them.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - accountID: The account.
    /// - Returns: The visible rows' paths, top to bottom.
    private func paths(_ model: AppModel, _ accountID: Int64 = 1) -> [String] {
        model.sidebar.sections.first { $0.id == accountID }.map(model.sidebar.folderRows)?.map(\.path) ?? []
    }

    // MARK: The picker

    /// The rows: the top level first, then possible parents as paths,
    /// without the label, what is inside it, its parent and parents that
    /// are no label; no "Create", and its own words.
    func testPickerRows() async throws {
        let (_, model) = await makeApp()
        let acme: MovePickerModel = try await openPicker(for: 13, model)
        XCTAssertEqual(acme.prompt, "Move “Acme” into…")
        XCTAssertEqual(acme.accountName, "Work")
        XCTAssertEqual(
            acme.results.map(\.title), ["Top level of Work", "Alarm / Notion", "Receipts", "Suppliers", "Suppliers / Paid"])
        XCTAssertEqual(acme.results.map(\.mailboxID), [nil, 18, 15, 16, 17])
        XCTAssertEqual(acme.arrowsHint, "choose")
        XCTAssertEqual(acme.enterHint, "move here")
        acme.query = "nothing like it"
        XCTAssertEqual(acme.results, [])
        XCTAssertNil(acme.createName)
        XCTAssertNil(acme.choice)
        model.closeMovePicker()

        let clients: MovePickerModel = try await openPicker(for: 12, model)
        XCTAssertEqual(
            clients.results.map(\.title), ["Alarm / Notion", "Receipts", "Suppliers", "Suppliers / Paid"],
            "it is at the top level already")
        model.closeMovePicker()

        let old: MovePickerModel = try await openPicker(for: 22, in: 2, model)
        XCTAssertEqual(old.results.map(\.title), ["Top level of Personal", "Inbox", "Taxes"], "folders can be inside Inbox here")
        XCTAssertEqual(old.results.map(\.mailboxID), [nil, 20, 23])
        model.closeMovePicker()

        let folder: MovableFolder = MovableFolder(
            try XCTUnwrap(model.sidebar.mailbox(id: 22)), in: try XCTUnwrap(model.sidebar.sections.last))
        await model.moveFolder(folder, into: 20)
        XCTAssertEqual(model.sidebar.mailbox(id: 22)?.name, "INBOX.Old")
        let inside: MovePickerModel = try await openPicker(for: 22, in: 2, model)
        XCTAssertEqual(inside.results.map(\.title), ["Top level of Personal", "Projects", "Taxes"], "it is in Inbox already")
        model.closeMovePicker()
        await model.undoFromBar()
        XCTAssertEqual(model.sidebar.mailbox(id: 22)?.name, "Projects.Old")
    }

    /// Hierarchies with different delimiters in one account: a folder's own
    /// one says where it is and what is inside it, whichever folder is listed first.
    func testPickerRowsInTwoHierarchies() async throws {
        let (service, model) = await makeApp()
        for (id, name) in [(24, "Shared"), (25, "Shared/Q1"), (26, "Shared/Q1/May")] {
            service.addMailbox(id: Int64(id), accountID: 2, name: name, kind: .folder, delimiter: "/")
        }
        await model.sidebar.load()
        let picker: MovePickerModel = try await openPicker(for: 25, in: 2, model)
        XCTAssertEqual(
            picker.results.map(\.title), ["Top level of Personal", "Inbox", "Projects", "Projects / Old", "Taxes"])
        model.closeMovePicker()
        let old: MovePickerModel = try await openPicker(for: 22, in: 2, model)
        XCTAssertEqual(
            old.results.map(\.title),
            ["Top level of Personal", "Inbox", "Shared", "Shared / Q1", "Shared / Q1 / May", "Taxes"])
    }

    /// The picker goes with the folder it is for, and drops a parent that went.
    func testPickerFollowsVanishedFolders() async throws {
        let (service, model) = await makeApp()
        let picker: MovePickerModel = try await openPicker(for: 13, model)
        try service.deleteMailbox(accountId: 1, secret: "pw", mailboxId: 15)
        await model.sidebar.load()
        XCTAssertEqual(picker.results.map(\.title), ["Top level of Work", "Alarm / Notion", "Suppliers", "Suppliers / Paid"])
        XCTAssertNotNil(model.movePicker)
        try service.deleteMailbox(accountId: 1, secret: "pw", mailboxId: 13)
        await model.sidebar.load()
        XCTAssertNil(model.movePicker)
    }

    // MARK: Moving

    /// The move keeps the id and the selection, takes the sublabels and
    /// their closed state with it, opens the new parent, reads the saved
    /// searches again and offers Undo, which moves it back.
    func testMovingIntoAnother() async throws {
        let (service, model) = await makeApp()
        model.sidebar.toggleLabel("Clients/Acme", account: 1)
        model.sidebar.toggleLabel("Suppliers", account: 1)
        await model.selectMailbox(13)
        let picker: MovePickerModel = try await openPicker(for: 13, model)
        _ = try service.saveSearch(name: "Acme", query: "in:Suppliers/Acme", sort: .relevance)
        await model.choose(.destination(try XCTUnwrap(picker.results.first { $0.mailboxID == 16 })))
        XCTAssertNil(model.movePicker)
        XCTAssertEqual(service.folderCalls, ["move 13 into 16"])
        XCTAssertEqual(model.sidebar.mailbox(id: 14)?.name, "Suppliers/Acme/Contracts")
        XCTAssertEqual(
            paths(model), ["Alarm", "Alarm/Notion", "Clients", "Receipts", "Suppliers", "Suppliers/Acme", "Suppliers/Paid"])
        XCTAssertFalse(model.sidebar.isLabelExpanded("Suppliers/Acme", account: 1))
        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 13))
        XCTAssertEqual(model.undo.offer?.label, "“Acme” moved into “Suppliers”")
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Acme"])

        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls.last, "move 13 into 12")
        XCTAssertEqual(model.sidebar.mailbox(id: 14)?.name, "Clients/Acme/Contracts")
        XCTAssertFalse(model.sidebar.isLabelExpanded("Clients/Acme", account: 1))
        XCTAssertNil(model.errorToast)
    }

    /// To the top level and back, also from a parent that is no label of its own, and with a "." server.
    func testMovingToTheTopLevel() async throws {
        let (service, model) = await makeApp()
        let picker: MovePickerModel = try await openPicker(for: 18, model)
        await model.choose(.destination(try XCTUnwrap(picker.results.first)))
        XCTAssertEqual(model.sidebar.mailbox(id: 18)?.name, "Notion")
        XCTAssertEqual(model.undo.offer?.label, "“Notion” moved to the top level")
        await model.undoFromBar()
        XCTAssertEqual(model.sidebar.mailbox(id: 18)?.name, "Alarm/Notion")

        let old: MovePickerModel = try await openPicker(for: 22, in: 2, model)
        await model.choose(.destination(try XCTUnwrap(old.results.first { $0.mailboxID == 23 })))
        XCTAssertEqual(model.sidebar.mailbox(id: 22)?.name, "Taxes.Old")
        await model.undoFromBar()
        XCTAssertEqual(
            service.folderCalls,
            ["move 18 to the top", "move 18 into Alarm", "move 22 into 23", "move 22 into 21"])
    }

    /// Where it is already nothing is sent; a folder that is no longer
    /// where the move was asked for is refused.
    func testNothingToMoveAndStaleFolder() async throws {
        let (service, model) = await makeApp()
        let section: AccountSection = try XCTUnwrap(model.sidebar.sections.first)
        let acme: MovableFolder = MovableFolder(try XCTUnwrap(model.sidebar.mailbox(id: 13)), in: section)
        await model.moveFolder(acme, into: 12)
        XCTAssertEqual(service.folderCalls, [])
        XCTAssertNil(model.undo.offer)

        _ = try service.moveMailbox(accountId: 1, secret: "pw", mailboxId: 13, parent: .topLevel)
        await model.sidebar.load()
        await model.moveFolder(acme, into: 16)
        XCTAssertEqual(service.folderCalls, ["move 13 to the top"])
        XCTAssertEqual(model.errorToast?.message, "Move failed: mailbox not found")
    }

    /// After a failure the rows, their closed state and the selection are
    /// as before; a taken name is said in the account's words.
    func testFailures() async throws {
        let (service, model) = await makeApp()
        service.addMailbox(id: 19, accountID: 1, name: "Suppliers/Acme", kind: .folder)
        service.addMailbox(id: 24, accountID: 2, name: "Taxes.Old", kind: .folder, delimiter: ".")
        await model.sidebar.load()
        model.sidebar.toggleLabel("Suppliers", account: 1)
        let before: [String] = paths(model)
        var picker: MovePickerModel = try await openPicker(for: 13, model)
        await model.choose(.destination(try XCTUnwrap(picker.results.first { $0.mailboxID == 16 })))
        XCTAssertEqual(model.errorToast?.message, "Move failed: a label with this name already exists here")
        XCTAssertEqual(paths(model), before)
        XCTAssertNil(model.undo.offer)

        picker = try await openPicker(for: 22, in: 2, model)
        await model.choose(.destination(try XCTUnwrap(picker.results.first { $0.mailboxID == 23 })))
        XCTAssertEqual(model.errorToast?.message, "Move failed: a folder with this name already exists here")

        service.folderError = RimuError.Network(message: "timed out")
        picker = try await openPicker(for: 13, model)
        await model.choose(.destination(try XCTUnwrap(picker.results.first)))
        XCTAssertEqual(model.errorToast?.message, "Move failed: \(ErrorText.describe(RimuError.Network(message: "timed out")))")
        XCTAssertEqual(paths(model), before)
    }

    /// An offer whose folder or earlier parent went cannot be taken back.
    func testUndoGoesWithItsFolders() async throws {
        for gone: Int64 in [13, 12] {
            let (service, model) = await makeApp()
            let picker: MovePickerModel = try await openPicker(for: 13, model)
            await model.choose(.destination(try XCTUnwrap(picker.results.first { $0.mailboxID == 16 })))
            XCTAssertNotNil(model.undo.offer)
            try service.deleteMailbox(accountId: 1, secret: "pw", mailboxId: gone)
            await model.sidebar.load()
            XCTAssertNil(model.undo.offer, "\(gone)")
        }
    }

    // MARK: Dragging

    /// The rows of an account as they would lie on screen: the header at 0,
    /// then the rows, each at its indent.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - accountID: The account.
    /// - Returns: The area.
    private func area(_ model: AppModel, _ accountID: Int64 = 1) -> LabelDropArea {
        let rows: [LabelRow] = model.sidebar.sections.first { $0.id == accountID }.map(model.sidebar.folderRows) ?? []
        return LabelDropArea(
            rows: rows.enumerated().map { index, row in
                let indent: CGFloat = 20 + CGFloat(row.depth) * 14
                return LabelDropArea.Row(
                    row: row, frame: CGRect(x: indent, y: 30 + CGFloat(index) * Self.step, width: 230 - indent, height: 28))
            },
            header: CGRect(x: 20, y: 0, width: 210, height: 24), visible: CGRect(x: 0, y: 0, width: 232, height: 600))
    }

    /// The middle of a row in `area`.
    ///
    /// - Parameters:
    ///   - path: The row's path.
    ///   - model: The app model.
    /// - Returns: The point.
    private func middle(of path: String, _ model: AppModel) throws -> CGPoint {
        let frame: CGRect = try XCTUnwrap(area(model).rows.first { $0.row.path == path }?.frame)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Drag a row to a point.
    ///
    /// - Parameters:
    ///   - path: The row's path.
    ///   - point: The pointer.
    ///   - model: The app model.
    private func drag(_ path: String, to point: CGPoint, _ model: AppModel) throws {
        let row: LabelRow = try XCTUnwrap(area(model).rows.first { $0.row.path == path }?.row)
        model.dragLabel(row, icon: .tag, to: point, in: area(model))
    }

    /// Which rows and the header take a dragged label.
    func testDropTargets() async throws {
        let (_, model) = await makeApp()
        let taking: [String: Bool] = [
            "Alarm": false, "Alarm/Notion": true, "Clients": false, "Clients/Acme": false, "Clients/Acme/Contracts": false,
            "Receipts": true, "Suppliers": true, "Suppliers/Paid": true,
        ]
        for (path, isTaking) in taking {
            try drag("Clients/Acme", to: try middle(of: path, model), model)
            XCTAssertEqual(model.labelDrag.drop, isTaking ? .into(path) : nil, path)
        }
        try drag("Clients/Acme", to: CGPoint(x: 100, y: 12), model)
        XCTAssertEqual(model.labelDrag.drop, .into(nil))
        XCTAssertEqual(model.labelDrag.drop(in: 1), .into(nil))
        XCTAssertNil(model.labelDrag.drop(in: 2), "the other account's rows show nothing")
        try drag("Clients", to: CGPoint(x: 100, y: 12), model)
        XCTAssertNil(model.labelDrag.drop, "it is at the top level already")
        try drag("Clients/Acme", to: CGPoint(x: 400, y: 160), model)
        XCTAssertNil(model.labelDrag.drop, "outside the sidebar")
        XCTAssertTrue(model.labelDrag.carries("Clients/Acme/Contracts", accountID: 1))
        XCTAssertFalse(model.labelDrag.carries("Clients", accountID: 1))
        XCTAssertFalse(model.labelDrag.carries("Clients/Acme", accountID: 2))
    }

    /// Dropping moves the label; over no place, or after Esc, nothing is sent.
    func testDropping() async throws {
        let (service, model) = await makeApp()
        try drag("Clients/Acme", to: try middle(of: "Suppliers", model), model)
        await model.dropLabel().value
        XCTAssertEqual(service.folderCalls, ["move 13 into 16"])
        XCTAssertNil(model.labelDrag.dragged)
        XCTAssertEqual(model.undo.offer?.label, "“Acme” moved into “Suppliers”")

        try drag("Suppliers/Acme", to: CGPoint(x: 100, y: 12), model)
        await model.dropLabel().value
        XCTAssertEqual(service.folderCalls.last, "move 13 to the top")

        try drag("Acme", to: try middle(of: "Acme", model), model)
        await model.dropLabel().value
        try drag("Acme", to: try middle(of: "Suppliers", model), model)
        model.labelDrag.cancel()
        await model.dropLabel().value
        XCTAssertEqual(service.folderCalls.count, 2)
    }

    /// Nothing is dragged while something is open; a dragged label that goes
    /// ends the drag. A parent that is no label of its own, and any label
    /// while the account's folders can't be changed, has no place in another one.
    func testNoDrag() async throws {
        let (service, model) = await makeApp()
        try drag("Alarm", to: try middle(of: "Suppliers", model), model)
        XCTAssertNil(model.labelDrag.drop)
        model.labelDrag.cancel()
        model.openFolderMenu(.folderList(accountID: 1), at: .zero)
        try drag("Receipts", to: try middle(of: "Suppliers", model), model)
        XCTAssertNil(model.labelDrag.dragged)
        model.closeRowMenu()
        try drag("Receipts", to: try middle(of: "Suppliers", model), model)
        XCTAssertNotNil(model.labelDrag.dragged)
        try service.deleteMailbox(accountId: 1, secret: "pw", mailboxId: 15)
        await model.sidebar.load()
        XCTAssertNil(model.labelDrag.dragged)

        model.push.record(.pushDisconnected(accountId: 1, error: "timed out", retryIn: 40))
        try drag("Clients/Acme", to: try middle(of: "Suppliers", model), model)
        XCTAssertNotNil(model.labelDrag.dragged)
        XCTAssertNil(model.labelDrag.drop)
        try drag("Clients/Acme", to: CGPoint(x: 100, y: 12), model)
        XCTAssertNil(model.labelDrag.drop, "the header")
    }

    /// Resting on a closed parent opens it; passing over it does not.
    func testRestingOpensAClosedParent() async throws {
        let (_, model) = await makeApp()
        model.sidebar.toggleLabel("Suppliers", account: 1)
        model.labelDrag.openDelay = .seconds(60)
        try drag("Receipts", to: try middle(of: "Suppliers", model), model)
        XCTAssertFalse(model.sidebar.isLabelExpanded("Suppliers", account: 1))
        try drag("Receipts", to: try middle(of: "Clients", model), model)
        model.labelDrag.openDelay = .zero
        try drag("Receipts", to: try middle(of: "Suppliers", model), model)
        for _ in 0..<200 where !model.sidebar.isLabelExpanded("Suppliers", account: 1) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(model.sidebar.isLabelExpanded("Suppliers", account: 1))
        XCTAssertEqual(model.labelDrag.drop, .into("Suppliers"))
    }
}
