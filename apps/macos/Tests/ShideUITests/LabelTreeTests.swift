import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// Collapsible Labels / Folders and nested labels in the sidebar (Figma
/// "Account folders shown" 79:6664, "… labels collapsed" 143:14519, "… parent
/// label collapsed" 144:15776).
@MainActor
final class LabelTreeTests: XCTestCase {
    /// A folder mailbox of account 1.
    ///
    /// - Parameters:
    ///   - id: The mailbox id.
    ///   - name: The server name.
    /// - Returns: The mailbox.
    private func folder(_ id: Int64, _ name: String) -> MailboxInfo {
        MailboxInfo(id: id, accountId: 1, name: name, kind: .folder, total: 0, unread: 0)
    }

    // MARK: The tree

    /// Paths become a tree: real and virtual parents, several levels, last part as the title.
    func testTreeFromNames() {
        let nodes: [LabelNode] = LabelTree.build([
            folder(1, "Alarm.com/[Notion]"),
            folder(2, "Clients"),
            folder(3, "Clients/Acme"),
            folder(4, "Work/2026/Q1"),
        ])
        XCTAssertEqual(nodes.map(\.title), ["Alarm.com", "Clients", "Work"])
        let alarm: LabelNode = nodes[0]
        XCTAssertNil(alarm.mailbox, "Alarm.com is not a label of its own")
        XCTAssertEqual(alarm.children.map(\.title), ["[Notion]"])
        XCTAssertEqual(alarm.children[0].mailbox?.id, 1)
        XCTAssertEqual(alarm.children[0].path, "Alarm.com/[Notion]")
        XCTAssertEqual(nodes[1].mailbox?.id, 2, "a parent that is a label keeps its mailbox")
        XCTAssertEqual(nodes[1].children.map(\.title), ["Acme"])
        let q1: LabelNode? = nodes[2].children.first?.children.first
        XCTAssertEqual(q1?.title, "Q1")
        XCTAssertEqual(q1?.depth, 2)
        XCTAssertEqual(nodes[2].children.first?.mailbox, nil, "Work/2026 is virtual too")
    }

    /// Parents and children are sorted alphabetically, case-insensitively.
    func testSortOrder() {
        let nodes: [LabelNode] = LabelTree.build([
            folder(1, "receipts"), folder(2, "Clients/zeta"), folder(3, "Clients/Acme"), folder(4, "Invoices"),
            folder(5, "Clients"),
        ])
        XCTAssertEqual(nodes.map(\.title), ["Clients", "Invoices", "receipts"])
        XCTAssertEqual(nodes[0].children.map(\.title), ["Acme", "zeta"])
    }

    /// Gmail's "[Gmail]/" prefix is not a parent.
    func testGmailPrefixStaysTopLevel() {
        let nodes: [LabelNode] = LabelTree.build([folder(1, "[Gmail]/Important"), folder(2, "Clients")])
        XCTAssertEqual(nodes.map(\.title), ["Clients", "Important"])
        XCTAssertTrue(nodes.allSatisfy(\.children.isEmpty))
    }

    /// Visible rows: children of collapsed parents are hidden; rows know depth and disclosure.
    func testVisibleRows() {
        let nodes: [LabelNode] = LabelTree.build([
            folder(2, "Clients"), folder(3, "Clients/Acme"), folder(4, "Invoices"), folder(5, "Clients/Acme/Old"),
        ])
        let collapsed: [LabelRow] = LabelTree.visibleRows(nodes, expanded: [])
        XCTAssertEqual(collapsed.map(\.title), ["Clients", "Invoices"])
        XCTAssertEqual(collapsed.map(\.disclosure), [.collapsed, .none])

        let open: [LabelRow] = LabelTree.visibleRows(nodes, expanded: ["Clients"])
        XCTAssertEqual(open.map(\.title), ["Clients", "Acme", "Invoices"])
        XCTAssertEqual(open.map(\.depth), [0, 1, 0])
        XCTAssertEqual(open.map(\.disclosure), [.expanded, .collapsed, .none])

        let deep: [LabelRow] = LabelTree.visibleRows(nodes, expanded: ["Clients", "Clients/Acme"])
        XCTAssertEqual(deep.map(\.title), ["Clients", "Acme", "Old", "Invoices"])
        XCTAssertEqual(
            LabelTree.visibleRows(nodes, expanded: ["Clients/Acme"]).map(\.title), ["Clients", "Invoices"],
            "an open child under a closed parent stays hidden")
        for disclosure in [LabelRow.Disclosure.none, .collapsed, .expanded] {
            _ = disclosure.isExpanded
        }
    }

    // MARK: The sidebar model

    /// A model over a Gmail account with Clients, Clients/Acme, Invoices and Receipts.
    ///
    /// - Parameter preferences: The preference store (shared for a "restart").
    /// - Returns: The fake and the loaded model.
    private func makeSidebar(_ preferences: MemoryPreferences = MemoryPreferences()) async -> (FakeMailService, SidebarModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 21, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 22, accountID: 1, name: "Invoices", kind: .folder)
        service.addMailbox(id: 23, accountID: 1, name: "Receipts", kind: .folder)
        let sidebar: SidebarModel = SidebarModel(
            service: service, expansion: AccountExpansionStore(preferences: preferences),
            folders: SidebarFolderStore(preferences: preferences))
        await sidebar.load()
        return (service, sidebar)
    }

    /// The list starts collapsed and its header counts every label; opened, it lists the top level.
    func testCollapsedListShowsTheCount() async {
        let (_, sidebar) = await makeSidebar()
        let section: AccountSection = sidebar.sections[0]
        XCTAssertFalse(sidebar.isFolderListExpanded(1))
        XCTAssertEqual(sidebar.folderCount(section), 4)
        XCTAssertTrue(sidebar.folderRows(section).isEmpty)
        sidebar.toggleFolderList(1)
        XCTAssertEqual(sidebar.folderRows(section).map(\.title), ["Clients", "Invoices", "Receipts"])
    }

    /// Collapsing a parent (or the list) hides the selected label but keeps it selected.
    func testCollapseKeepsTheSelection() async {
        let (_, sidebar) = await makeSidebar()
        let section: AccountSection = sidebar.sections[0]
        sidebar.toggleFolderList(1)
        sidebar.toggleLabel("Clients", account: 1)
        XCTAssertEqual(sidebar.folderRows(section).map(\.title), ["Clients", "Acme", "Invoices", "Receipts"])
        sidebar.select(.mailbox(id: 21))
        sidebar.toggleLabel("Clients", account: 1)
        XCTAssertEqual(sidebar.folderRows(section).map(\.title), ["Clients", "Invoices", "Receipts"])
        XCTAssertEqual(sidebar.selection, .mailbox(id: 21))
        sidebar.toggleFolderList(1)
        XCTAssertEqual(sidebar.selection, .mailbox(id: 21))
        sidebar.toggleFolderList(1)
        sidebar.toggleLabel("Clients", account: 1)
        XCTAssertTrue(sidebar.folderRows(section).contains { $0.mailbox?.id == 21 }, "shown again once revealed")
    }

    /// The list's and each parent's state are remembered per account and label.
    func testPersistence() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        let (_, first) = await makeSidebar(preferences)
        first.toggleFolderList(1)
        first.toggleLabel("Clients", account: 1)
        let (_, second) = await makeSidebar(preferences)
        XCTAssertTrue(second.isFolderListExpanded(1))
        XCTAssertTrue(second.isLabelExpanded("Clients", account: 1))
        XCTAssertFalse(second.isLabelExpanded("Clients", account: 2), "per account")
        XCTAssertFalse(second.isFolderListExpanded(2))

        let store: SidebarFolderStore = SidebarFolderStore(preferences: preferences)
        XCTAssertEqual(store.loadLists(), [1])
        XCTAssertEqual(store.loadLabels(), [1: ["Clients"]])
        second.forgetExpansion(1)
        XCTAssertEqual(store.loadLists(), [])
        XCTAssertEqual(store.loadLabels(), [:])
    }
}
