import Foundation
import RimuCore
import XCTest

@testable import RimuUI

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

    /// Visible rows: everything shows but the children of closed parents; rows know depth and disclosure.
    func testVisibleRows() {
        let nodes: [LabelNode] = LabelTree.build([
            folder(2, "Clients"), folder(3, "Clients/Acme"), folder(4, "Invoices"), folder(5, "Clients/Acme/Old"),
        ])
        let collapsed: [LabelRow] = LabelTree.visibleRows(nodes, collapsed: ["Clients"], accountID: 1)
        XCTAssertEqual(collapsed.map(\.title), ["Clients", "Invoices"])
        XCTAssertEqual(collapsed.map(\.disclosure), [.collapsed, .none])

        let open: [LabelRow] = LabelTree.visibleRows(nodes, collapsed: ["Clients/Acme"], accountID: 1)
        XCTAssertEqual(open.map(\.title), ["Clients", "Acme", "Invoices"])
        XCTAssertEqual(open.map(\.depth), [0, 1, 0])
        XCTAssertEqual(open.map(\.disclosure), [.expanded, .collapsed, .none])

        let deep: [LabelRow] = LabelTree.visibleRows(nodes, collapsed: [], accountID: 1)
        XCTAssertEqual(deep.map(\.title), ["Clients", "Acme", "Old", "Invoices"])
        XCTAssertEqual(deep.map(\.disclosure), [.expanded, .expanded, .none, .none])
        XCTAssertEqual(
            LabelTree.visibleRows(nodes, collapsed: ["Clients"], accountID: 1).map(\.title), ["Clients", "Invoices"],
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

    /// The list and every parent in it start open, in an account that starts
    /// closed; a closed list has no rows and its header counts every label.
    func testTheListAndItsParentsStartOpen() async {
        let (_, sidebar) = await makeSidebar()
        let section: AccountSection = sidebar.sections[0]
        XCTAssertFalse(sidebar.isExpanded(1))
        XCTAssertTrue(sidebar.isFolderListExpanded(1))
        XCTAssertTrue(sidebar.isLabelExpanded("Clients", account: 1))
        XCTAssertEqual(sidebar.folderRows(section).map(\.title), ["Clients", "Acme", "Invoices", "Receipts"])
        sidebar.toggleFolderList(1)
        XCTAssertFalse(sidebar.isFolderListExpanded(1))
        XCTAssertEqual(sidebar.folderCount(section), 4)
        XCTAssertTrue(sidebar.folderRows(section).isEmpty)
    }

    /// What older versions stored as open is not taken for closed.
    func testStoredOpenSetsAreNotReadAsClosed() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set([NSNumber(value: 1)], forKey: "sidebar.expandedFolderLists")
        preferences.set(["1": ["Clients"]], forKey: "sidebar.expandedLabels")
        let (_, sidebar) = await makeSidebar(preferences)
        XCTAssertTrue(sidebar.isFolderListExpanded(1))
        XCTAssertTrue(sidebar.isLabelExpanded("Clients", account: 1))
    }

    /// Collapsing a parent (or the list) hides the selected label but keeps it selected.
    func testCollapseKeepsTheSelection() async {
        let (_, sidebar) = await makeSidebar()
        let section: AccountSection = sidebar.sections[0]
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
        XCTAssertFalse(second.isFolderListExpanded(1))
        XCTAssertFalse(second.isLabelExpanded("Clients", account: 1))
        XCTAssertTrue(second.isLabelExpanded("Clients", account: 2), "per account")
        XCTAssertTrue(second.isFolderListExpanded(2))

        let store: SidebarFolderStore = SidebarFolderStore(preferences: preferences)
        XCTAssertEqual(store.loadLists(), [1])
        XCTAssertEqual(store.loadLabels(), [1: ["Clients"]])
        second.forgetExpansion(1)
        XCTAssertEqual(store.loadLists(), [])
        XCTAssertEqual(store.loadLabels(), [:])
    }
}

/// Selecting a parent that is not a label of its own lists the mail of every
/// label under it (`mailboxesConversations`).
@MainActor
final class LabelGroupTests: XCTestCase {
    /// A Gmail account "Work" with "Alarm.com/Notion" (30), "Alarm.com/Ops/Pager" (31),
    /// "Invoices" (32), and messages 1…3 in Notion, 4 in Pager, 5 in Invoices.
    ///
    /// - Parameter pageSize: Rows per window.
    /// - Returns: The fake and the model.
    private func makeApp(pageSize: UInt32 = 100) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 30, accountID: 1, name: "Alarm.com/Notion", kind: .folder)
        service.addMailbox(id: 31, accountID: 1, name: "Alarm.com/Ops/Pager", kind: .folder)
        service.addMailbox(id: 32, accountID: 1, name: "Invoices", kind: .folder)
        service.addMessages([1, 2, 3], to: 30)
        service.addMessages([4], to: 31)
        service.addMessages([5], to: 32)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            pageSize: pageSize,
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// The parent's row selects every label under it, at any depth; the title names the parent.
    func testSelectingAVirtualParent() async {
        let (service, model) = await makeApp()
        let section: AccountSection = model.sidebar.sections[0]
        let row: LabelRow? = model.sidebar.folderRows(section).first { $0.title == "Alarm.com" }
        XCTAssertNil(row?.mailbox)
        XCTAssertEqual(row?.selection, .labelGroup(accountID: 1, path: "Alarm.com"))

        await model.select(.labelGroup(accountID: 1, path: "Alarm.com"))
        XCTAssertEqual(service.mailboxesCalls.last.map(Set.init), [30, 31])
        XCTAssertEqual(Set(model.list.rows.map(\.id)), [1, 2, 3, 4])
        XCTAssertEqual(model.list.rows.first { $0.id == 4 }?.mailboxId, 31, "each row names its own mailbox")
        XCTAssertEqual(model.toolbarTitle, "Work · Alarm.com")
        XCTAssertEqual(model.mailboxTabIcon, section.account.usesLabels ? .tag : .folder, "the account's label or folder icon")
        XCTAssertEqual(model.sidebar.unread(of: .labelGroup(accountID: 1, path: "Alarm.com")), 0)
        XCTAssertTrue(model.list.showsConversations)
        XCTAssertNil(model.list.mailboxContext, "rows name their own mailbox")

        model.sidebar.toggleFolderList(1)
        XCTAssertEqual(model.sidebar.selection, .labelGroup(accountID: 1, path: "Alarm.com"), "survives collapse")
    }

    /// The list pages through the parent's mail like any mailbox, and reloads live.
    func testPagingAndReload() async {
        let (service, model) = await makeApp(pageSize: 2)
        await model.select(.labelGroup(accountID: 1, path: "Alarm.com"))
        XCTAssertEqual(model.list.rows.count, 2)
        await model.list.loadMore()
        XCTAssertEqual(model.list.rows.count, 4)
        service.addMessages([6], to: 31)
        await model.refreshLive()
        XCTAssertTrue(model.list.rows.contains { $0.id == 6 })
    }

    /// Archive from the parent's list acts through the row's own mailbox.
    func testActionUsesTheRowsMailbox() async {
        let (service, model) = await makeApp()
        await model.select(.labelGroup(accountID: 1, path: "Alarm.com"))
        await model.open(4)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: 31), [])
        XCTAssertEqual(service.ids(in: 30), [1, 2, 3])
    }
}
