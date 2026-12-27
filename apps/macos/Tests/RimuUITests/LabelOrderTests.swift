import CoreGraphics
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The user's own order of labels (Figma "Folder levels"): how it is kept,
/// shown and followed, where a dragged label lands between rows, moves with
/// a place and their Undo, and "Sort A to Z".
@MainActor
final class LabelOrderTests: XCTestCase {
    /// The height of a row and of the 1 pt under it, in the drag tests' area.
    private static let step: CGFloat = 29

    /// A Gmail account 1 "Work" (inbox 10, labels 12 "Clients", 13
    /// "Clients/Acme", 14 "Clients/Acme/Contracts", 15 "Receipts", 16
    /// "Suppliers", 17 "Suppliers/Paid", 18 "Zoo/Notion", whose parent is no
    /// label) and an IMAP account 2 "Personal" with a "." delimiter (inbox
    /// 20, folders 21 "Projects", 22 "Taxes").
    ///
    /// - Parameter preferences: Where the sidebar's state is kept.
    /// - Returns: The fake and the model, showing Gmail's inbox.
    private func makeApp(preferences: PreferenceStore = MemoryPreferences()) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for (id, name) in [
            (12, "Clients"), (13, "Clients/Acme"), (14, "Clients/Acme/Contracts"), (15, "Receipts"), (16, "Suppliers"),
            (17, "Suppliers/Paid"), (18, "Zoo/Notion"),
        ] {
            service.addMailbox(id: Int64(id), accountID: 1, name: name, kind: .folder)
        }
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        for (id, name) in [(21, "Projects"), (22, "Taxes")] {
            service.addMailbox(id: Int64(id), accountID: 2, name: name, kind: .folder, delimiter: ".")
        }
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: preferences, dock: NotificationTests.FakeDock(), notifications: NotificationTests.FakePoster(),
                isAppActive: { false }, activateApp: {})
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, model)
    }

    /// The account's label paths as the sidebar draws them.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - accountID: The account.
    /// - Returns: The visible rows' paths, top to bottom.
    private func paths(_ model: AppModel, _ accountID: Int64 = 1) -> [String] {
        rows(model, accountID).map(\.path)
    }

    /// The account's label rows.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - accountID: The account.
    /// - Returns: The visible rows, top to bottom.
    private func rows(_ model: AppModel, _ accountID: Int64 = 1) -> [LabelRow] {
        model.sidebar.sections.first { $0.id == accountID }.map(model.sidebar.folderRows) ?? []
    }

    /// The rows as they would lie on screen: the header at 0, then the rows, each at its indent from 20.
    ///
    /// - Parameter model: The app model.
    /// - Returns: The area.
    private func area(_ model: AppModel) -> LabelDropArea {
        LabelDropArea(
            rows: rows(model).enumerated().map { index, row in
                let indent: CGFloat = 20 + CGFloat(row.depth) * 14
                return LabelDropArea.Row(
                    row: row, frame: CGRect(x: indent, y: 30 + CGFloat(index) * Self.step, width: 230 - indent, height: 28))
            },
            header: CGRect(x: 20, y: 0, width: 210, height: 24), visible: CGRect(x: 0, y: 0, width: 232, height: 600))
    }

    /// Drag a row to an edge of another one, at the column of a level.
    ///
    /// - Parameters:
    ///   - path: The dragged row's path.
    ///   - edge: The edge.
    ///   - target: The other row's path.
    ///   - depth: The level the pointer is over.
    ///   - model: The app model.
    private func drag(_ path: String, to edge: LabelGap.Edge, of target: String, depth: Int, _ model: AppModel) throws {
        let area: LabelDropArea = area(model)
        let row: LabelRow = try XCTUnwrap(area.rows.first { $0.row.path == path }?.row)
        let frame: CGRect = try XCTUnwrap(area.rows.first { $0.row.path == target }?.frame)
        let y: CGFloat = edge == .top ? frame.minY + 2 : frame.maxY - 2
        model.dragLabel(row, icon: .tag, to: CGPoint(x: 24 + CGFloat(depth) * 14 + 7, y: y), in: area)
    }

    /// The gap the dragged label is over.
    ///
    /// - Parameter model: The app model.
    /// - Returns: The gap; `nil` for a row, the header or no place.
    private func gap(_ model: AppModel) -> LabelGap? {
        if case .between(let gap) = model.labelDrag.drop {
            return gap
        }
        return nil
    }

    // MARK: The order

    /// Named labels in their order, unknown ones last A to Z; a level without an order A to Z.
    func testSorting() {
        let order: LabelOrder = LabelOrder(levels: ["": ["Zoo", "gone", "Clients"], "Clients": []])
        XCTAssertEqual(order.sorted(["new", "Clients", "Alpha", "Zoo"], under: nil), ["Zoo", "Clients", "Alpha", "new"])
        XCTAssertEqual(order.sorted(["b", "A"], under: "Clients"), ["A", "b"])
        XCTAssertFalse(order.isOwn(under: "Clients"))
        XCTAssertTrue(LabelOrder().isEmpty)
    }

    /// A place is after the nearest label that is still there; a level that
    /// is A to Z stays so when the place is the label's own there, or starts no order.
    func testPutting() {
        var order: LabelOrder = LabelOrder()
        order.put("B", at: LabelPlace(preceding: ["A"], startsOrder: true), under: nil, among: ["A", "C"])
        XCTAssertTrue(order.isEmpty)
        order.put("C", at: LabelPlace(preceding: [], startsOrder: false), under: nil, among: ["A", "C"])
        XCTAssertTrue(order.isEmpty)
        order.put("C", at: LabelPlace(preceding: [], startsOrder: true), under: nil, among: ["A", "C"])
        XCTAssertEqual(order.levels, ["": ["C", "A"]])
        order.put("B", at: LabelPlace(preceding: ["gone", "C"], startsOrder: false), under: nil, among: ["C", "A"])
        XCTAssertEqual(order.levels, ["": ["C", "B", "A"]])
    }

    /// Renames and moves carry a label's place and the levels under it; what went is forgotten.
    func testFollowing() {
        var order: LabelOrder = LabelOrder(levels: ["": ["Z", "A"], "A": ["y", "x"], "A/y": ["2", "1"], "AB": ["q", "p"]])
        order.follow(from: "A", to: "M", delimiter: "/")
        order.forget("A", delimiter: "/")
        XCTAssertEqual(order.levels, ["": ["Z", "M"], "M": ["y", "x"], "M/y": ["2", "1"], "AB": ["q", "p"]])
        order.follow(from: "M/y", to: "Z/y", delimiter: "/")
        order.forget("M/y", delimiter: "/")
        XCTAssertEqual(order.levels, ["": ["Z", "M"], "M": ["x"], "Z/y": ["2", "1"], "AB": ["q", "p"]])
    }

    /// The order is stored per account and level, and read again.
    func testStore() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let store: SidebarFolderStore = SidebarFolderStore(preferences: preferences)
        XCTAssertEqual(store.loadOrder(), [:])
        let orders: [Int64: LabelOrder] = [1: LabelOrder(levels: ["": ["b", "a"], "a": ["2", "1"]]), 2: LabelOrder()]
        store.saveOrder(orders)
        XCTAssertEqual(SidebarFolderStore(preferences: preferences).loadOrder(), [1: LabelOrder(levels: ["": ["b", "a"], "a": ["2", "1"]])])
        preferences.set(["1": "nonsense", "x": ["": ["a"]]], forKey: SidebarFolderStore.orderKey)
        XCTAssertEqual(store.loadOrder(), [:])
    }

    // MARK: Between rows

    /// The quarters of a row are the places around it, its middle is the row.
    func testZones() async throws {
        let (_, model) = await makeApp()
        let area: LabelDropArea = area(model)
        let zones: [(CGFloat, Int, LabelDropArea.Zone)] = [
            (24, 0, .above), (36, 0, .above), (37, 0, .middle), (51, 0, .middle), (52, 0, .below), (58, 0, .below), (60, 1, .above),
        ]
        for (y, index, zone) in zones {
            let hit = try XCTUnwrap(area.hit(at: CGPoint(x: 100, y: y)), "\(y)")
            XCTAssertEqual(hit.index, index, "\(y)")
            XCTAssertEqual(hit.zone, zone, "\(y)")
        }
        XCTAssertNil(area.hit(at: CGPoint(x: 100, y: 23)))
        XCTAssertNil(area.hit(at: CGPoint(x: 100, y: 590)))
        XCTAssertNil(area.hit(at: CGPoint(x: 400, y: 40)))
    }

    /// At the end of open parents the pointer's column picks the level: the
    /// top level after "Clients", inside it after "Acme", or inside "Acme".
    func testPickingTheLevel() async throws {
        let (_, model) = await makeApp()
        let expected: [(Int, String?, String?, Int)] = [
            (-1, nil, "Clients", 0), (0, nil, "Clients", 0), (1, "Clients", "Acme", 1), (2, "Clients/Acme", "Contracts", 2),
            (8, "Clients/Acme", "Contracts", 2),
        ]
        for (column, parent, after, depth) in expected {
            try drag("Suppliers", to: .bottom, of: "Clients/Acme/Contracts", depth: column, model)
            XCTAssertEqual(
                gap(model),
                LabelGap(parent: parent, after: after, depth: depth, row: "Clients/Acme/Contracts", edge: .bottom), "\(column)")
        }
        // The same place from the row below.
        try drag("Suppliers", to: .top, of: "Receipts", depth: 1, model)
        XCTAssertEqual(gap(model)?.parent, "Clients")
        // Under an open parent's own row there is only its first place.
        try drag("Suppliers", to: .bottom, of: "Clients", depth: 0, model)
        XCTAssertEqual(gap(model), LabelGap(parent: "Clients", after: nil, depth: 1, row: "Clients", edge: .bottom))
        // Above everything.
        try drag("Suppliers", to: .top, of: "Clients", depth: 3, model)
        XCTAssertEqual(gap(model), LabelGap(parent: nil, after: nil, depth: 0, row: "Clients", edge: .top))
    }

    /// No line where nothing would change: at the label's own place, inside
    /// it, and in a parent that is no label of its own.
    func testNoLine() async throws {
        let (_, model) = await makeApp()
        for edge in [LabelGap.Edge.top, .bottom] {
            try drag("Receipts", to: edge, of: "Receipts", depth: 0, model)
            XCTAssertNil(model.labelDrag.drop)
        }
        try drag("Clients", to: .bottom, of: "Clients", depth: 1, model)
        XCTAssertNil(model.labelDrag.drop)
        try drag("Clients", to: .bottom, of: "Clients/Acme", depth: 2, model)
        XCTAssertNil(model.labelDrag.drop)
        try drag("Receipts", to: .bottom, of: "Zoo", depth: 1, model)
        XCTAssertNil(model.labelDrag.drop, "Zoo is no label")
        try drag("Receipts", to: .bottom, of: "Zoo/Notion", depth: 1, model)
        XCTAssertEqual(gap(model)?.depth, 0, "only the top level is offered at its end")
        try drag("Receipts", to: .top, of: "Receipts", depth: 1, model)
        XCTAssertEqual(gap(model)?.parent, "Clients", "its own top edge is the end of the parent above")
    }

    // MARK: Reordering

    /// Another place in the level is local: nothing is sent, no toast, and
    /// it is there at the next start; a new label goes last.
    func testReordering() async throws {
        let preferences: MemoryPreferences = MemoryPreferences()
        let (service, model) = await makeApp(preferences: preferences)
        try drag("Suppliers", to: .top, of: "Clients", depth: 0, model)
        await model.dropLabel().value
        let expected: [String] = [
            "Suppliers", "Suppliers/Paid", "Clients", "Clients/Acme", "Clients/Acme/Contracts", "Receipts", "Zoo", "Zoo/Notion",
        ]
        XCTAssertEqual(paths(model), expected)
        XCTAssertEqual(service.folderCalls, [])
        XCTAssertNil(model.undo.offer)
        service.addMailbox(id: 30, accountID: 1, name: "Alpha", kind: .folder)
        await model.sidebar.load()
        XCTAssertEqual(paths(model), expected + ["Alpha"])
        let (_, again) = await makeApp(preferences: preferences)
        XCTAssertEqual(paths(again), expected)
        XCTAssertEqual(paths(again, 2), ["Projects", "Taxes"], "the other account keeps A to Z")
    }

    /// It also works while the account is offline, where places in other
    /// levels are not offered, and for a parent that is no label of its own.
    func testReorderingOffline() async throws {
        let (service, model) = await makeApp()
        model.push.record(.pushDisconnected(accountId: 1, error: "timed out", retryIn: 40))
        try drag("Suppliers", to: .top, of: "Receipts", depth: 2, model)
        XCTAssertEqual(gap(model)?.depth, 0)
        await model.dropLabel().value
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Clients", "Suppliers", "Receipts", "Zoo"])
        try drag("Clients/Acme", to: .bottom, of: "Receipts", depth: 0, model)
        XCTAssertNil(model.labelDrag.drop)
        try drag("Zoo", to: .top, of: "Clients", depth: 0, model)
        await model.dropLabel().value
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Zoo", "Clients", "Suppliers", "Receipts"])
        XCTAssertEqual(service.folderCalls, [])
    }

    /// "Move Up" and "Move Down" step within the level, where there is a step to make.
    func testMovingUpAndDown() async throws {
        let (_, model) = await makeApp()
        let top: [LabelRow] = rows(model).filter { $0.depth == 0 }
        XCTAssertEqual(top.map(\.moves), [[.down], [.up, .down], [.up, .down], [.up]])
        XCTAssertEqual(rows(model).first { $0.title == "Contracts" }?.moves, [])
        model.moveLabel(top[1], by: .up)
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Receipts", "Clients", "Suppliers", "Zoo"])
        model.moveLabel(try XCTUnwrap(rows(model).first { $0.title == "Clients" }), by: .down)
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Receipts", "Suppliers", "Clients", "Zoo"])
        model.moveLabel(try XCTUnwrap(rows(model).first { $0.title == "Zoo" }), by: .down)
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Receipts", "Suppliers", "Clients", "Zoo"])
    }

    // MARK: Following

    /// The order follows a renamed label and a moved parent, and forgets a
    /// deleted one and a removed account.
    func testFollowingTheServer() async throws {
        let (service, model) = await makeApp()
        model.sidebar.setLabelOrder(
            LabelOrder(levels: ["": ["Suppliers", "Receipts", "Clients", "Zoo"], "Clients/Acme": ["Contracts"]]), account: 1)
        model.beginRenameFolder(.folder(accountID: 1, mailboxID: 15))
        model.folderEdit.text = "Bills"
        await model.commitFolderEdit()
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Suppliers", "Bills", "Clients", "Zoo"])
        XCTAssertEqual(model.sidebar.order(of: 1).levels[""], ["Suppliers", "Bills", "Clients", "Zoo"])
        await model.undoFromBar()
        XCTAssertEqual(model.sidebar.order(of: 1).levels[""], ["Suppliers", "Receipts", "Clients", "Zoo"])

        let section: AccountSection = try XCTUnwrap(model.sidebar.sections.first)
        let clients: MovableFolder = MovableFolder(try XCTUnwrap(model.sidebar.mailbox(id: 12)), in: section)
        await model.moveFolder(clients, into: 16)
        XCTAssertEqual(
            model.sidebar.order(of: 1).levels, ["": ["Suppliers", "Receipts", "Zoo"], "Suppliers/Clients/Acme": ["Contracts"]])

        try service.deleteMailbox(accountId: 1, secret: "pw", mailboxId: 15)
        await model.sidebar.load()
        XCTAssertEqual(model.sidebar.order(of: 1).levels[""], ["Suppliers", "Zoo"])
        model.sidebar.forgetExpansion(1)
        XCTAssertTrue(model.sidebar.order(of: 1).isEmpty)
    }

    /// A drop between rows of another parent moves the label there and puts
    /// it in that place; Undo brings back the parent, the place and the
    /// other level's A to Z.
    func testMovingToAPlaceAndUndo() async throws {
        let (service, model) = await makeApp()
        service.addMailbox(id: 31, accountID: 1, name: "Clients/Beta", kind: .folder)
        await model.sidebar.load()
        let ordered: [String] = ["Zoo", "Receipts", "Suppliers", "Clients"]
        model.sidebar.setLabelOrder(LabelOrder(levels: ["": ordered]), account: 1)
        try drag("Receipts", to: .bottom, of: "Clients", depth: 1, model)
        await model.dropLabel().value
        XCTAssertEqual(service.folderCalls, ["move 15 into 12"])
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Zoo", "Suppliers", "Clients"])
        XCTAssertEqual(model.sidebar.labelTitles(under: "Clients", account: 1), ["Receipts", "Acme", "Beta"])
        XCTAssertEqual(model.undo.offer?.label, "“Receipts” moved into “Clients”")
        await model.undoFromBar()
        XCTAssertEqual(service.folderCalls.last, "move 15 to the top")
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ordered)
        XCTAssertEqual(model.sidebar.order(of: 1).levels, ["": ordered])
    }

    /// A read of the folders that began before a move, and in which another
    /// folder went, still shows the old path: the moved folder keeps its order
    /// and stays closed. What went for good is forgotten by the next read.
    func testAReadFromBeforeAMoveKeepsTheOrder() async throws {
        let (service, model) = await makeApp()
        service.addMailbox(id: 31, accountID: 1, name: "Clients/Acme/Zulu", kind: .folder)
        await model.sidebar.load()
        model.sidebar.setLabelOrder(
            LabelOrder(levels: ["Clients/Acme": ["Zulu", "Contracts"], "Receipts": ["Old"]]), account: 1)
        model.sidebar.toggleLabel("Clients/Acme", account: 1)
        service.removeMailbox(id: 15)
        service.mailboxesHold.holdNext()
        let refresh: Task<Void, Never> = Task { await model.sidebar.load() }
        try await QuickReplyFixtures.waitUntil { service.mailboxesHold.isHolding }
        let folder: MovableFolder = MovableFolder(
            try XCTUnwrap(model.sidebar.mailbox(id: 13)), in: try XCTUnwrap(model.sidebar.sections.first))
        let move: Task<Void, Never> = Task { await model.moveFolder(folder, into: 16) }
        try await QuickReplyFixtures.waitUntil { model.sidebar.collapsedLabels[1]?.contains("Suppliers/Acme") == true }
        service.mailboxesHold.release()
        await refresh.value
        await move.value
        await model.sidebar.load()
        XCTAssertEqual(model.sidebar.collapsedLabels[1], ["Suppliers/Acme"])
        XCTAssertEqual(model.sidebar.order(of: 1).levels, ["Suppliers/Acme": ["Zulu", "Contracts"]])
    }

    /// A move that fails leaves the order as it was.
    func testFailedMoveKeepsTheOrder() async throws {
        let (service, model) = await makeApp()
        model.sidebar.setLabelOrder(LabelOrder(levels: ["": ["Zoo", "Receipts"]]), account: 1)
        let before: [String] = paths(model)
        service.folderError = RimuError.Network(message: "timed out")
        try drag("Receipts", to: .bottom, of: "Clients", depth: 1, model)
        await model.dropLabel().value
        XCTAssertNotNil(model.errorToast)
        XCTAssertEqual(paths(model), before)
        XCTAssertEqual(model.sidebar.order(of: 1).levels, ["": ["Zoo", "Receipts"]])
    }

    // MARK: Sort A to Z

    /// The header's menu has it only with an order of its own, also offline;
    /// it drops every level's order, and Undo brings it back.
    func testSortingAToZ() async throws {
        let (service, model) = await makeApp()
        let header: FolderMenuSubject = .folderList(accountID: 1)
        XCTAssertEqual(model.folderMenuEntries(for: header), [.item(.newLabel, enabled: true)])
        model.sidebar.setLabelOrder(LabelOrder(levels: ["": ["Zoo", "Receipts"]]), account: 1)
        XCTAssertEqual(
            model.folderMenuEntries(for: header), [.item(.newLabel, enabled: true), .separator, .item(.sortLabels, enabled: true)])
        XCTAssertEqual(model.folderMenuEntries(for: .folderList(accountID: 2)), [.item(.newFolder, enabled: true)])
        let before: [String] = paths(model)
        model.push.record(.pushDisconnected(accountId: 1, error: "timed out", retryIn: 40))
        model.openFolderMenu(header, at: .zero)
        await model.chooseRowMenu(.sortLabels)
        XCTAssertEqual(rows(model).filter { $0.depth == 0 }.map(\.title), ["Clients", "Receipts", "Suppliers", "Zoo"])
        XCTAssertEqual(model.undo.offer?.label, "Labels sorted A to Z")
        XCTAssertTrue(model.sidebar.order(of: 1).isEmpty)
        await model.undoFromBar()
        XCTAssertEqual(paths(model), before)
        XCTAssertEqual(service.folderCalls, [])
    }

    // MARK: Pickers

    /// The Move and Label pickers and the picker for moving a label follow the order.
    func testPickersFollowTheOrder() async throws {
        let (_, model) = await makeApp()
        let order: LabelOrder = LabelOrder(levels: ["": ["Zoo", "Suppliers", "Receipts"]])
        model.sidebar.setLabelOrder(order, account: 1)
        let titles: [String] = [
            "Zoo / Notion", "Suppliers", "Suppliers / Paid", "Receipts", "Clients", "Clients / Acme", "Clients / Acme / Contracts",
        ]
        let section: AccountSection = try XCTUnwrap(model.sidebar.sections.first)
        XCTAssertEqual(MovePicker.labels(in: section, order: order).map(\.title), titles)
        XCTAssertEqual(MovePicker.destinations(in: section, order: order, excluding: []).map(\.title), ["Inbox"] + titles)
        model.openFolderMovePicker(for: .folder(accountID: 1, mailboxID: 15))
        XCTAssertEqual(model.movePicker?.results.map(\.title), titles.filter { $0 != "Receipts" })
    }
}
