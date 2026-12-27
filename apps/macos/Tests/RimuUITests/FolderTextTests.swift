import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The pure parts of folder management: the menus per row, account kind and
/// connection, every sentence of the delete confirmation and the toasts,
/// the name field's model, path arithmetic and the label tree with a "."
/// delimiter (Figma "35 · Folder management").
@MainActor
final class FolderTextTests: XCTestCase {
    // MARK: Menus

    /// The lines a row kind has, by account kind, enabled or not.
    ///
    /// - Parameters:
    ///   - kind: The row.
    ///   - usesLabels: Gmail or not.
    /// - Returns: The titles expected.
    private func expectedTitles(_ kind: FolderRowKind, usesLabels: Bool) -> [String] {
        switch kind {
        case .ordinary:
            return [usesLabels ? "New Label Inside…" : "New Folder Inside…", "Rename", "Move…", "Delete…"]
        case .role:
            return usesLabels ? [] : ["New Folder Inside…"]
        case .group:
            return []
        case .header, .account:
            return [usesLabels ? "New Label…" : "New Folder…"]
        }
    }

    /// Every row kind × account kind × what is in the way: the lines of the
    /// states board; when something is in the way they are all disabled, and
    /// the reason and what helps follow.
    func testFolderMenuForEveryRowKind() {
        for kind in FolderRowKind.allCases {
            for usesLabels in [true, false] {
                for block: FolderChangeBlock? in [nil] + FolderChangeBlock.allCases {
                    let context: String = "\(kind) labels=\(usesLabels) block=\(String(describing: block))"
                    var entries: [RowMenuEntry] = RowMenu.folder(
                        kind, usesLabels: usesLabels, account: "Work", block: block, hasOwnOrder: false)
                    if let block, !entries.isEmpty {
                        XCTAssertEqual(
                            entries.suffix(3),
                            [
                                .separator, .reason(block.reason(account: "Work", usesLabels: usesLabels)),
                                .item(block.remedy, enabled: true),
                            ], context)
                        entries.removeLast(3)
                    }
                    let titles: [String] = entries.compactMap { entry in
                        if case .item(let item, _) = entry {
                            return item.title
                        }
                        return nil
                    }
                    XCTAssertEqual(titles, expectedTitles(kind, usesLabels: usesLabels), context)
                    XCTAssertTrue(entries.allSatisfy { $0 == .item(itemOf($0), enabled: block == nil) }, context)
                }
            }
        }
    }

    /// "Sort A to Z" stands in a group of its own, above a reason, enabled
    /// also then; only the header of an account with an order of its own has it.
    func testSortInTheHeaderMenu() {
        for kind in FolderRowKind.allCases {
            for block: FolderChangeBlock? in [nil] + FolderChangeBlock.allCases {
                let entries: [RowMenuEntry] = RowMenu.folder(
                    kind, usesLabels: true, account: "Work", block: block, hasOwnOrder: true)
                XCTAssertEqual(entries.contains(.item(.sortLabels, enabled: true)), kind == .header, "\(kind)")
            }
        }
        XCTAssertEqual(
            RowMenu.folder(.header, usesLabels: true, account: "Work", block: .offline, hasOwnOrder: true),
            [
                .item(.newLabel, enabled: false), .separator, .item(.sortLabels, enabled: true), .separator,
                .reason(FolderChangeBlock.offline.reason(account: "Work", usesLabels: true)), .item(.tryAgain, enabled: true),
            ])
        XCTAssertEqual(RowMenuItem.sortLabels.title, "Sort A to Z")
        XCTAssertEqual(FolderDeleteText.sorted(isLabel: true), "Labels sorted A to Z")
        XCTAssertEqual(FolderDeleteText.sorted(isLabel: false), "Folders sorted A to Z")
    }

    /// The words and the item for each reason.
    func testReasons() {
        XCTAssertEqual(
            FolderChangeBlock.offline.reason(account: "Work", usesLabels: true), "Labels can’t be changed while Work is offline.")
        XCTAssertEqual(
            FolderChangeBlock.signIn.reason(account: "Home", usesLabels: false),
            "Folders can’t be changed until you sign in to Home again.")
        XCTAssertEqual(FolderChangeBlock.offline.remedy.title, "Try Again")
        XCTAssertEqual(FolderChangeBlock.signIn.remedy.title, "Sign In Again…")
    }

    /// The reason counts in the menu's height, by the lines its words take
    /// at every text size, and the arrow keys pass over it.
    func testReasonRow() {
        let entries: [RowMenuEntry] = RowMenu.folder(
            .header, usesLabels: true, account: "Work", block: .offline, hasOwnOrder: false)
        XCTAssertEqual(RowMenu.size(of: entries).height, 10 + 28 + 9 + 34 + 28)
        XCTAssertEqual(RowMenuReason.height(of: "Offline.", scale: 1), 20)
        let long: String = FolderChangeBlock.offline.reason(account: "a.very.long.address@some.example", usesLabels: false)
        XCTAssertGreaterThan(RowMenuReason.height(of: long, scale: 1), 34)
        for size in TextSize.allCases {
            XCTAssertGreaterThanOrEqual(RowMenuReason.lines(of: long, scale: size.scale), 2, "\(size)")
        }
        XCTAssertEqual(RowMenu.highlight(after: nil, by: 1, in: entries), 3)
        XCTAssertEqual(RowMenu.highlight(after: nil, by: -1, in: entries), 3)
        XCTAssertFalse(RowMenu.canChoose(.reason("x")))
    }

    /// The item of a line.
    ///
    /// - Parameter entry: The line.
    /// - Returns: Its item (`.reply` for a separator or a reason).
    private func itemOf(_ entry: RowMenuEntry) -> RowMenuItem {
        if case .item(let item, _) = entry {
            return item
        }
        return .reply
    }

    /// The new items have no keycap in any preset and read as their titles.
    func testFolderItemsHaveNoKeys() {
        let items: [RowMenuItem] = [.newLabelInside, .newFolderInside, .newLabel, .newFolder, .renameFolder, .moveFolder, .deleteFolder, .sortLabels, .tryAgain, .signInAgain]
        for item in items {
            XCTAssertNil(item.key)
            for preset in KeymapPreset.allCases {
                XCTAssertNil(item.key(in: preset), "\(item) \(preset)")
            }
        }
    }

    /// A folder row offers every enabled line of its menu as an accessibility action, in order.
    func testEnabledItemsOfAMenu() {
        XCTAssertEqual(
            RowAccessibility.enabledItems(of: RowMenu.folder(.ordinary, usesLabels: true, account: "Work", block: nil, hasOwnOrder: false)),
            [.newLabelInside, .renameFolder, .moveFolder, .deleteFolder])
        XCTAssertEqual(
            RowAccessibility.enabledItems(of: RowMenu.folder(.ordinary, usesLabels: false, account: "Work", block: .offline, hasOwnOrder: false)),
            [.tryAgain])
    }

    // MARK: Delete confirmation

    /// The titles.
    func testTitles() {
        XCTAssertEqual(FolderDeleteText.title(name: "Receipts", isLabel: true), "Delete the label “Receipts”?")
        XCTAssertEqual(FolderDeleteText.title(name: "Receipts", isLabel: false), "Delete the folder “Receipts”?")
    }

    /// Folder bodies for 0, 1 and many conversations, subfolders and rules.
    func testFolderBodies() {
        /// The body of a folder.
        func body(_ conversations: UInt64, _ subfolders: [String], _ rules: UInt64) -> String {
            FolderDeleteText.body(FolderDeleteSummary(conversations: conversations, subfolders: subfolders, rules: rules), isLabel: false)
        }
        let undone: String = "This can’t be undone."
        XCTAssertEqual(body(0, [], 0), "")
        XCTAssertEqual(body(1, [], 0), "Its 1 conversation is deleted from the server. \(undone)")
        XCTAssertEqual(body(128, [], 0), "Its 128 conversations are deleted from the server. \(undone)")
        XCTAssertEqual(body(0, ["Acme"], 0), "Its subfolder “Acme” is deleted from the server. \(undone)")
        XCTAssertEqual(body(0, ["Acme", "Beta", "Gamma"], 0), "Its 3 subfolders are deleted from the server. \(undone)")
        XCTAssertEqual(body(1, ["Acme"], 0), "Its subfolder “Acme” and 1 conversation are deleted from the server. \(undone)")
        XCTAssertEqual(
            body(342, ["Acme"], 2),
            "Its subfolder “Acme” and 342 conversations are deleted from the server. This can’t be undone.\n\n"
                + "2 rules move mail to this folder. They stop working until you pick another folder.")
        XCTAssertEqual(body(5, ["A", "B"], 0), "Its 2 subfolders and 5 conversations are deleted from the server. \(undone)")
        XCTAssertEqual(body(0, [], 1), "1 rule moves mail to this folder. It stops working until you pick another folder.")
        XCTAssertEqual(body(0, [], 3), "3 rules move mail to this folder. They stop working until you pick another folder.")
    }

    /// Label bodies for 0, 1 and many conversations, sublabels and rules.
    func testLabelBodies() {
        /// The body of a label.
        func body(_ conversations: UInt64, _ subfolders: [String], _ rules: UInt64) -> String {
            FolderDeleteText.body(FolderDeleteSummary(conversations: conversations, subfolders: subfolders, rules: rules), isLabel: true)
        }
        XCTAssertEqual(body(0, [], 0), "")
        XCTAssertEqual(body(1, [], 0), "Its 1 conversation loses this label and stays in All Mail.")
        XCTAssertEqual(body(128, [], 0), "Its 128 conversations lose this label and stay in All Mail.")
        XCTAssertEqual(body(0, ["Acme"], 0), "Its sublabel “Acme” is deleted too.")
        XCTAssertEqual(body(0, ["Acme", "Beta"], 0), "Its 2 sublabels are deleted too.")
        XCTAssertEqual(
            body(3, ["Acme"], 1),
            "Its 3 conversations lose this label and stay in All Mail. Its sublabel “Acme” is deleted too.\n\n"
                + "1 rule adds this label. It stops working until you pick another label.")
        XCTAssertEqual(body(0, [], 2), "2 rules add this label. They stop working until you pick another label.")
    }

    /// Toasts, notices, the new row's name and the field's VoiceOver label.
    func testToastsAndNotices() {
        XCTAssertEqual(FolderDeleteText.created("New Label", isLabel: true), "Label “New Label” created")
        XCTAssertEqual(FolderDeleteText.created("Receipts", isLabel: false), "Folder “Receipts” created")
        XCTAssertEqual(FolderDeleteText.renamed("Receipts 2026"), "Renamed to “Receipts 2026”")
        XCTAssertEqual(FolderDeleteText.deleted("Receipts", isLabel: true), "Label “Receipts” deleted")
        XCTAssertEqual(FolderDeleteText.deleted("Receipts", isLabel: false), "Folder “Receipts” deleted")
        XCTAssertEqual(FolderDeleteText.failed(.create, reason: "x"), "Create failed: x")
        XCTAssertEqual(FolderDeleteText.failed(.rename, reason: "a folder with this name exists"), "Rename failed: a folder with this name exists")
        XCTAssertEqual(FolderDeleteText.failed(.delete, reason: "the server refused"), "Delete failed: the server refused")
        XCTAssertEqual(FolderDeleteText.newName(isLabel: true), "New Label")
        XCTAssertEqual(FolderDeleteText.newName(isLabel: false), "New Folder")
        XCTAssertEqual(FolderDeleteText.fieldLabel(renaming: nil, isLabel: true), "Name of the new label")
        XCTAssertEqual(FolderDeleteText.fieldLabel(renaming: nil, isLabel: false), "Name of the new folder")
        XCTAssertEqual(FolderDeleteText.fieldLabel(renaming: "Receipts", isLabel: true), "Name of Receipts")
    }

    /// Which folders go without asking.
    func testDeletesWithoutAsking() {
        XCTAssertTrue(FolderDeleteSummary(conversations: 0, subfolders: [], rules: 0).deletesWithoutAsking)
        XCTAssertFalse(FolderDeleteSummary(conversations: 1, subfolders: [], rules: 0).deletesWithoutAsking)
        XCTAssertFalse(FolderDeleteSummary(conversations: 0, subfolders: ["A"], rules: 0).deletesWithoutAsking)
        XCTAssertFalse(FolderDeleteSummary(conversations: 0, subfolders: [], rules: 1).deletesWithoutAsking)
    }

    // MARK: The name field

    /// A new row starts with "New Label" and keeps it on Return; spaces are trimmed; empty cancels.
    func testNewFolderEdit() {
        let edit: FolderEditModel = FolderEditModel()
        XCTAssertNil(edit.finish(), "closed")
        edit.beginNew(accountID: 1, parent: .folder(mailboxID: 12, path: "Clients"), isLabel: true)
        XCTAssertEqual(edit.text, "New Label")
        XCTAssertEqual(edit.token, 1)
        XCTAssertEqual(edit.newRow?.accountID, 1)
        XCTAssertEqual(
            edit.finish(),
            .create(accountID: 1, parent: .folder(mailboxID: 12, path: "Clients"), name: "New Label", isLabel: true))
        XCTAssertNil(edit.edit, "closed after Return")

        edit.beginNew(accountID: 2, parent: nil, isLabel: false)
        XCTAssertEqual(edit.text, "New Folder")
        edit.text = "  Taxes  "
        XCTAssertEqual(edit.finish(), .create(accountID: 2, parent: nil, name: "Taxes", isLabel: false))

        edit.beginNew(accountID: 2, parent: .role(mailboxID: 20), isLabel: false)
        edit.text = "   "
        XCTAssertNil(edit.finish(), "an empty name creates nothing")
        XCTAssertNil(edit.edit)
    }

    /// A rename holds the current name; the same name or an empty one does nothing; Esc closes.
    func testRenameEdit() {
        let edit: FolderEditModel = FolderEditModel()
        edit.beginRename(accountID: 1, mailboxID: 14, path: "Receipts", name: "Receipts", isLabel: true)
        XCTAssertEqual(edit.text, "Receipts")
        XCTAssertEqual(edit.renamedID, 14)
        XCTAssertNil(edit.finish(), "unchanged")

        edit.beginRename(accountID: 1, mailboxID: 14, path: "Receipts", name: "Receipts", isLabel: true)
        edit.text = ""
        XCTAssertNil(edit.finish(), "empty")

        edit.beginRename(accountID: 1, mailboxID: 14, path: "Receipts", name: "Receipts", isLabel: true)
        edit.text = "Receipts 2026"
        XCTAssertEqual(
            edit.finish(),
            .rename(accountID: 1, mailboxID: 14, path: "Receipts", from: "Receipts", to: "Receipts 2026", isLabel: true))

        edit.beginRename(accountID: 1, mailboxID: 14, path: "Receipts", name: "Receipts", isLabel: true)
        edit.cancel()
        XCTAssertNil(edit.edit)
        XCTAssertEqual(edit.text, "")
    }

    // MARK: Paths and the tree

    /// Path arithmetic with "/" and ".".
    func testPaths() {
        XCTAssertTrue(SidebarFolderPaths.isSelfOrDescendant("Clients/Acme", of: "Clients", delimiter: "/"))
        XCTAssertTrue(SidebarFolderPaths.isSelfOrDescendant("Clients", of: "Clients", delimiter: "/"))
        XCTAssertFalse(SidebarFolderPaths.isSelfOrDescendant("ClientsX", of: "Clients", delimiter: "/"))
        XCTAssertFalse(SidebarFolderPaths.isSelfOrDescendant("Clients/Acme", of: "Clients", delimiter: "."))
        XCTAssertEqual(SidebarFolderPaths.moved("Clients/Acme/Q1", from: "Clients/Acme", to: "Clients/Acme Co", delimiter: "/"), "Clients/Acme Co/Q1")
        XCTAssertEqual(SidebarFolderPaths.moved("Invoices", from: "Clients", to: "Customers", delimiter: "/"), "Invoices")
        XCTAssertEqual(SidebarFolderPaths.moved("Clients.Acme", from: "Clients", to: "Customers", delimiter: "."), "Customers.Acme")
        XCTAssertEqual(SidebarFolderPaths.parent(of: "Clients/Acme", delimiter: "/"), "Clients")
        XCTAssertNil(SidebarFolderPaths.parent(of: "Clients", delimiter: "/"))
        XCTAssertEqual(SidebarFolderPaths.renamed("Clients.Acme", to: "Beta", delimiter: "."), "Clients.Beta")
        XCTAssertEqual(SidebarFolderPaths.renamed("Clients", to: "Customers", delimiter: "/"), "Customers")
    }

    /// The new row goes after the parent's last visible row, one deeper; at the end for the top level.
    func testNewRowPlace() {
        /// A visible row.
        func row(_ path: String, _ depth: Int) -> LabelRow {
            LabelRow(accountID: 1, path: path, title: path, mailbox: nil, depth: depth, disclosure: .none, moves: [])
        }
        let rows: [LabelRow] = [row("Clients", 0), row("Clients/Acme", 1), row("Invoices", 0), row("Receipts", 0)]
        XCTAssertEqual(SidebarFolderPaths.newRowPlace(in: rows, parentPath: "Clients", delimiter: "/").index, 2)
        XCTAssertEqual(SidebarFolderPaths.newRowPlace(in: rows, parentPath: "Clients", delimiter: "/").depth, 1)
        XCTAssertEqual(SidebarFolderPaths.newRowPlace(in: rows, parentPath: "Invoices", delimiter: "/").index, 3)
        XCTAssertEqual(SidebarFolderPaths.newRowPlace(in: rows, parentPath: nil, delimiter: "/").index, 4)
        XCTAssertEqual(SidebarFolderPaths.newRowPlace(in: rows, parentPath: nil, delimiter: "/").depth, 0)
    }

    /// A server whose delimiter is "." nests on "." and keeps "/" in names.
    func testTreeWithADotDelimiter() throws {
        /// A folder of account 1.
        func folder(_ id: Int64, _ name: String) -> MailboxInfo {
            MailboxInfo(id: id, accountId: 1, name: name, kind: .folder, total: 0, unread: 0)
        }
        let nodes: [LabelNode] = LabelTree.build(
            [folder(1, "Clients"), folder(2, "Clients.Acme"), folder(3, "A/B")], delimiter: ".")
        XCTAssertEqual(nodes.map(\.title), ["A/B", "Clients"])
        let clients: LabelNode = try XCTUnwrap(nodes.last)
        XCTAssertEqual(clients.children.map(\.path), ["Clients.Acme"])
        XCTAssertEqual(LabelTree.node(at: "Clients.Acme", in: nodes)?.mailbox?.id, 2)
        XCTAssertEqual(LabelTree.mailboxIDs(under: clients), [1, 2])
        XCTAssertEqual(MailboxOrdering.leafName(of: "Clients.Acme", delimiter: "."), "Acme")
        XCTAssertNil(LabelTree.node(at: "ClientsX", in: nodes))
    }
}
