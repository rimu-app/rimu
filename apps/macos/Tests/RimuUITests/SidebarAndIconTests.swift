import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The sidebar's structure (smart mailboxes, accounts, folders) and the Figma icon set.
@MainActor
final class SidebarAndIconTests: XCTestCase {
    /// Two accounts: one with inbox, a folder and Gmail's Starred; one with an inbox.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Personal")
        service.addAccount(id: 2, email: "work@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Receipts", kind: .folder)
        service.addMailbox(id: 12, accountID: 1, name: "[Gmail]/Starred", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "[Gmail]/Trash", kind: .trash)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        service.addMessages([3], to: 20, read: true)
        service.addMessages([4], to: 11, read: true)
        return service
    }

    /// A model over the fake.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model with its initial state loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// Loads asked for while one runs share a single following load, so the
    /// counts are never read several times at once.
    func testOverlappingLoadsAreCoalesced() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let before: Int = service.calls.filter { $0 == "smartMailboxes" }.count
        let loads: [Task<Void, Never>] = (0..<5).map { _ in Task { @MainActor in await model.sidebar.load() } }
        for load in loads {
            await load.value
        }
        let after: Int = service.calls.filter { $0 == "smartMailboxes" }.count
        XCTAssertEqual(after - before, 2, "the running load, then one more for everyone who asked meanwhile")
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A load asked for while one runs returns content read after the request.
    func testLoadDuringALoadSeesLaterChanges() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let first: Task<Void, Never> = Task { @MainActor in await model.sidebar.load() }
        await Task.yield()
        service.addMailbox(id: 21, accountID: 2, name: "Later", kind: .folder)
        await model.sidebar.load()
        await first.value
        XCTAssertNotNil(model.sidebar.mailbox(id: 21))
    }

    /// Smart mailboxes come first, in order, and All inboxes is selected on launch.
    func testSmartMailboxesFirstAndSelectedByDefault() async {
        let model: AppModel = await makeModel(makeService())
        XCTAssertEqual(
            model.sidebar.smart.map(\.kind),
            [.allInboxes, .starred, .snoozed, .drafts, .sent, .archive, .spam, .trash]
        )
        XCTAssertEqual(model.sidebar.selection, .smart(.allInboxes))
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3], "all inboxes across accounts")
        XCTAssertEqual(model.sidebar.unread(of: .smart(.allInboxes)), 2)
        XCTAssertEqual(model.sidebar.unread(of: .smart(.trash)), 0, "zero counts are hidden by the row")
        XCTAssertEqual(SmartMailboxText.title(of: .allInboxes), "All inboxes")
    }

    /// The account row's count is its inbox's unread; selecting an account's
    /// mailbox filters the list to it and titles it "<Account> · <Folder>".
    func testAccountItemsSelectTheirMailbox() async {
        let model: AppModel = await makeModel(makeService())
        XCTAssertEqual(model.sidebar.sections.map(\.account.id), [1, 2])
        XCTAssertEqual(model.sidebar.sections.map(\.name), ["Personal", "work@example.com"])
        XCTAssertEqual(model.sidebar.sections.map { $0.inbox?.unread ?? 0 }, [2, 0])

        await model.select(.mailbox(id: 20))

        XCTAssertEqual(model.sidebar.selection, .mailbox(id: 20))
        XCTAssertEqual(model.list.source, .mailbox(id: 20))
        XCTAssertEqual(model.list.rows.map(\.id), [3])
        XCTAssertEqual(model.sidebar.title(of: .mailbox(id: 20)), "work@example.com · Inbox")
        XCTAssertEqual(model.sidebar.title(of: .mailbox(id: 11)), "Personal · Receipts")
        XCTAssertEqual(model.sidebar.title(of: .mailbox(id: 12)), "Personal · Starred")
        XCTAssertEqual(model.sidebar.title(of: .mailbox(id: 13)), "Personal · Trash")
        await model.select(.mailbox(id: 11))
        XCTAssertEqual(model.list.rows.map(\.id), [4])
    }

    /// An account's items: the special mailboxes it has, in sidebar order, then
    /// its folders with their server names; starred-like folders are the Starred item.
    func testAccountItemsAndFolders() async {
        let model: AppModel = await makeModel(makeService())
        let personal: AccountSection = model.sidebar.sections[0]
        XCTAssertEqual(personal.items.map(MailboxOrdering.sidebarTitle(of:)), ["Inbox", "Starred", "Trash"])
        XCTAssertEqual(personal.items.map(\.id), [10, 12, 13])
        XCTAssertEqual(personal.folders.map(\.name), ["Receipts"])
        XCTAssertEqual(personal.foldersHeader, "Folders")
        XCTAssertTrue(model.sidebar.sections[1].folders.isEmpty)
    }

    /// Gmail accounts list labels (tag icon) under "Labels"; others folders under "Folders".
    func testLabelsVersusFolders() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Gmail", usesLabels: true)
        service.addAccount(id: 2, email: "me@fastmail.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 12, accountID: 1, name: "[Gmail]/All Mail", kind: .all)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Invoices", kind: .folder)
        let model: AppModel = await makeModel(service)
        let gmail: AccountSection = model.sidebar.sections[0]
        let work: AccountSection = model.sidebar.sections[1]
        XCTAssertEqual(gmail.foldersHeader, "Labels")
        XCTAssertEqual(work.foldersHeader, "Folders")
        XCTAssertEqual(gmail.items.map(MailboxOrdering.sidebarTitle(of:)), ["Inbox", "All Mail"])
        XCTAssertEqual(gmail.folders.map(MailboxOrdering.sidebarTitle(of:)), ["Clients/Acme"], "exact server name")
        XCTAssertEqual(gmail.icon(of: gmail.folders[0]), .tag)
        XCTAssertEqual(work.icon(of: work.folders[0]), .folder)
        XCTAssertEqual(gmail.icon(of: gmail.items[1]), .archive)
        XCTAssertEqual(model.sidebar.title(of: .mailbox(id: 21)), "Work · Invoices")
    }

    /// Accounts start collapsed; expanding is remembered in the preference store
    /// and read back by a new model.
    func testExpansionIsRemembered() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        let service: FakeMailService = makeService()
        let first: SidebarModel = SidebarModel(service: service, expansion: AccountExpansionStore(preferences: preferences))
        await first.load()
        XCTAssertFalse(first.isExpanded(1))
        XCTAssertFalse(first.isExpanded(2))

        first.toggleExpanded(2)
        XCTAssertTrue(first.isExpanded(2))
        XCTAssertFalse(first.isExpanded(1))

        let second: SidebarModel = SidebarModel(service: service, expansion: AccountExpansionStore(preferences: preferences))
        XCTAssertTrue(second.isExpanded(2))
        second.toggleExpanded(2)
        XCTAssertFalse(second.isExpanded(2))
        XCTAssertFalse(SidebarModel(service: service, expansion: AccountExpansionStore(preferences: preferences)).isExpanded(2))
    }

    /// Without folders an account has no folder list (the view then omits the header).
    func testNoFolders() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = await makeModel(service)
        XCTAssertTrue(model.sidebar.sections[0].folders.isEmpty)
    }

    /// Account dot colours cycle personal, work, oss.
    func testAccountColoursCycle() {
        XCTAssertEqual(Palette.accountColors.count, 3)
        XCTAssertEqual(Palette.accountColor(at: 3), Palette.accountColor(at: 0))
        XCTAssertEqual(Palette.accountColor(at: -1), Palette.accountColor(at: 2))
    }

    // MARK: Icons

    /// The parser reads M, L, C and Z, applies the offset, and rejects others.
    func testPathParser() throws {
        let path: Path = try IconPathParser.parse("M 0 0 L 4 0 L 4 2 Z", offset: CGPoint(x: 1, y: 2))
        XCTAssertEqual(path.boundingRect, CGRect(x: 1, y: 2, width: 4, height: 2))

        let curve: Path = try IconPathParser.parse("M0,0 C 0 4 4 4 4 0")
        XCTAssertFalse(curve.isEmpty)

        XCTAssertEqual(IconPathParser.tokenize("M1-2L3.5,4"), ["M", "1", "-2", "L", "3.5", "4"])
        XCTAssertThrowsError(try IconPathParser.parse("M 0 0 Q 1 1 2 2")) { error in
            XCTAssertEqual(error as? IconPathParser.ParseError, .unsupportedCommand("Q"))
        }
        XCTAssertThrowsError(try IconPathParser.parse("M 0")) { error in
            XCTAssertEqual(error as? IconPathParser.ParseError, .missingNumbers("M"))
        }
        XCTAssertThrowsError(try IconPathParser.parse("1 2"))
    }

    /// Every icon parses to non-empty paths that stay inside the 16x16 box.
    func testEveryIconParses() throws {
        XCTAssertGreaterThanOrEqual(Icon.allCases.count, 40)
        let box: CGRect = CGRect(x: 0, y: 0, width: 16, height: 16)
        for icon in Icon.allCases {
            let geometry: IconGeometry = icon.geometry
            var layers: [IconLayer] = [geometry.lines]
            if let facet = geometry.facet {
                layers.append(facet)
            }
            for layer in layers {
                XCTAssertFalse(layer.paths.isEmpty, icon.rawValue)
                for data in layer.paths {
                    let path: Path = try IconPathParser.parse(data, offset: CGPoint(x: layer.x, y: layer.y))
                    XCTAssertFalse(path.isEmpty, icon.rawValue)
                    XCTAssertTrue(box.insetBy(dx: -0.01, dy: -0.01).contains(path.boundingRect), "\(icon.rawValue) leaves its box")
                }
            }
        }
    }

    /// `icon/info` (Figma): one Lines path at (1.5, 1.5), an octagon with a dot and a stem, no facet.
    func testInfoIcon() {
        let geometry: IconGeometry = Icon.info.geometry
        XCTAssertNil(geometry.facet)
        XCTAssertEqual(geometry.lines.x, 1.5)
        XCTAssertEqual(geometry.lines.y, 1.5)
        XCTAssertEqual(
            geometry.lines.paths,
            ["M 6.5 3.25 L 6.5 4.5 M 6.5 6 L 6.5 9.75 M 4 0 L 9 0 L 13 4 L 13 9 L 9 13 L 4 13 L 0 9 L 0 4 L 4 0 Z"])
    }

    /// The icons the app needs exist in the set.
    func testIconsUsedByTheAppExist() {
        let needed: [String] = [
            "inbox", "star", "draft", "send", "archive", "spam", "trash", "folder", "search", "sidebar", "compose",
            "paperclip", "reply", "reply-all", "forward", "x", "mail", "image", "markdown", "outbox", "alert", "user",
            "info",
        ]
        for name in needed {
            XCTAssertNotNil(Icon(rawValue: name), name)
        }
        XCTAssertEqual(MailboxOrdering.icon(of: MailboxInfo(id: 1, accountId: 1, name: "Receipts", kind: .folder, total: 0, unread: 0)), .folder)
        XCTAssertEqual(AttachmentFormatting.icon(forMIME: "IMAGE/png"), .image)
        XCTAssertEqual(AttachmentFormatting.icon(forMIME: "application/pdf"), .draft)
    }
}
