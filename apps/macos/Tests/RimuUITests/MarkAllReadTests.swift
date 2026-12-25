import CoreGraphics
import XCTest

@testable import RimuCore
@testable import RimuUI

/// "Mark All as Read" from the sidebar's mailbox menu and the palette.
@MainActor
final class MarkAllReadTests: XCTestCase {
    /// A Gmail account (1) with Inbox 10 (1, 2 unread, 3 read), Trash 11 (4),
    /// labels "Clients/Acme" 12 (5) and "Clients/Zed" 13 (6) without
    /// "Clients" itself, and another account (2) with Inbox 20 (7); All
    /// inboxes shows.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "[Gmail]/Trash", kind: .trash)
        service.addMailbox(id: 12, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Clients/Zed", kind: .folder)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        service.addMessages([3], to: 10, read: true)
        service.addMessages([4], to: 11)
        service.addMessages([5], to: 12)
        service.addMessages([6], to: 13)
        service.addMessages([7], to: 20)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.select(.smart(.allInboxes))
        return (service, model)
    }

    /// The unread messages among some.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - ids: The messages.
    /// - Returns: The unread ones.
    private func unread(_ service: FakeMailService, _ ids: ClosedRange<UInt64>) -> [UInt64] {
        ids.filter { service.message($0)?.isRead == false }
    }

    /// Every sidebar row that lists mail has the item; a header and an account row have not.
    func testMenus() async {
        let (_, model) = await makeApp()
        for kind in [SmartMailbox.allInboxes, .starred, .snoozed, .drafts, .sent, .archive, .spam] {
            XCTAssertEqual(model.smartMailboxMenuEntries(for: kind), [.item(.markAllRead, enabled: true)])
        }
        XCTAssertEqual(
            model.folderMenuEntries(for: .role(accountID: 1, mailboxID: 10)), [.item(.markAllRead, enabled: true)],
            "Gmail's own mailboxes have no folder lines")
        XCTAssertEqual(
            model.folderMenuEntries(for: .role(accountID: 2, mailboxID: 20)),
            [.item(.markAllRead, enabled: true), .separator, .item(.newFolderInside, enabled: true)])
        XCTAssertEqual(
            model.folderMenuEntries(for: .labelGroup(accountID: 1, path: "Clients")), [.item(.markAllRead, enabled: true)])
        XCTAssertEqual(model.folderMenuEntries(for: .labelGroup(accountID: 1, path: "Gone")), [])
        XCTAssertFalse(model.folderMenuEntries(for: .account(1)).contains(.item(.markAllRead, enabled: true)))
        XCTAssertFalse(model.folderMenuEntries(for: .folderList(accountID: 1)).contains(.item(.markAllRead, enabled: true)))
        XCTAssertEqual(RowMenuItem.markAllRead.title, "Mark All as Read")
        XCTAssertNil(RowMenuItem.markAllRead.key)
    }

    /// A unified mailbox is marked across accounts, with the toast; one Undo
    /// takes the batch back, by the batch's id and no other.
    func testUnifiedMailboxAndUndo() async throws {
        let (service, model) = await makeApp()
        model.openSmartMailboxMenu(.allInboxes, at: CGPoint(x: 100, y: 60))
        XCTAssertEqual(model.rowMenuRing, .smartMailbox(.allInboxes))
        await model.chooseRowMenu(.markAllRead)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(unread(service, 1...7), [4, 5, 6])
        XCTAssertEqual(model.undo.offer?.label, "Marked 3 as read")
        XCTAssertEqual(model.sidebar.smart.first { $0.kind == .allInboxes }?.unread, 0)
        XCTAssertTrue(model.list.rows.allSatisfy(\.isRead))
        XCTAssertEqual(
            Set(model.delivery.pending), [.actions(accountID: 1), .actions(accountID: 2)], "The server hears after the undo window")

        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        guard case .markedAllRead(let batchID, _) = offer.kind else {
            return XCTFail("Not a batch: \(offer.kind)")
        }
        await model.perform(.undo)
        XCTAssertEqual(service.batches.undoCalls, [batchID])
        XCTAssertEqual(service.undoAllCalls, [])
        XCTAssertEqual(unread(service, 1...7), [1, 2, 4, 5, 6, 7])
        XCTAssertEqual(model.sidebar.smart.first { $0.kind == .allInboxes }?.unread, 3)
        XCTAssertNil(model.notice)
    }

    /// One mailbox, a folder and a parent row are marked by themselves.
    func testAccountMailboxAndParentRow() async {
        let (service, model) = await makeApp()
        model.openFolderMenu(.role(accountID: 1, mailboxID: 11), at: .zero)
        await model.chooseRowMenu(.markAllRead)
        XCTAssertEqual(unread(service, 1...7), [1, 2, 5, 6, 7])
        XCTAssertEqual(model.undo.offer?.label, "Marked read", "One message has the single wording")
        XCTAssertEqual(model.undo.offer?.accountID, 1)
        model.openFolderMenu(.labelGroup(accountID: 1, path: "Clients"), at: .zero)
        XCTAssertEqual(model.rowMenuRing, .folder(.labelGroup(accountID: 1, path: "Clients")))
        await model.chooseRowMenu(.markAllRead)
        XCTAssertEqual(unread(service, 1...7), [1, 2, 7])
    }

    /// With nothing unread nothing is said; a failure is a notice.
    func testNothingUnreadAndFailure() async {
        let (service, model) = await makeApp()
        await model.markAllRead(in: .smart(.sent))
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.notice)
        service.batches.fail(with: RimuError.Invalid(message: "disk full"))
        await model.markAllRead(in: .smart(.allInboxes))
        XCTAssertNil(model.undo.offer)
        XCTAssertTrue(model.notice?.hasPrefix("Mark All as Read failed: ") == true, model.notice ?? "no notice")
    }

    /// An undo that comes too late says so.
    func testUndoTooLate() async {
        let (service, model) = await makeApp()
        await model.markAllRead(in: .mailboxes([10]))
        service.batches.markSent()
        await model.undoFromBar()
        XCTAssertEqual(model.notice, "Too late to undo: the change already reached the server.")
    }

    /// The palette has the command for the shown mailbox, and none in a search.
    func testPalette() async throws {
        let (service, model) = await makeApp()
        let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.title == "Mark All as Read" })
        XCTAssertEqual(entry.action, .markAllRead(.smart(.allInboxes)))
        await model.startPaletteEntry(entry).value
        XCTAssertEqual(unread(service, 1...7), [4, 5, 6])
        await model.select(.outbox)
        XCTAssertNil(model.paletteEntries().first { $0.title == "Mark All as Read" })
    }

    /// VoiceOver has the menu's lines as actions on the row.
    func testAccessibilityActions() async {
        let (service, model) = await makeApp()
        XCTAssertEqual(model.rowAccessibilityActions(for: .smartMailbox(.allInboxes)), [.markAllRead])
        XCTAssertEqual(model.rowAccessibilityActions(for: .folder(.role(accountID: 1, mailboxID: 10))), [.markAllRead])
        await model.performRowAccessibilityAction(.markAllRead, on: .smartMailbox(.allInboxes), at: .zero)
        XCTAssertEqual(unread(service, 1...7), [4, 5, 6])
    }
}
