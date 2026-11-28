import Foundation
import ShideCore
import SwiftUI
import XCTest

@testable import ShideUI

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
            passwords: PasswordStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// Smart mailboxes come first, in order, and All inboxes is selected on launch.
    func testSmartMailboxesFirstAndSelectedByDefault() async {
        let model: AppModel = await makeModel(makeService())
        XCTAssertEqual(
            model.sidebar.smart.map(\.kind),
            [.allInboxes, .starred, .drafts, .sent, .archive, .spam, .trash]
        )
        XCTAssertEqual(model.sidebar.selection, .smart(.allInboxes))
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3], "all inboxes across accounts")
        XCTAssertEqual(model.sidebar.unread(of: .smart(.allInboxes)), 2)
        XCTAssertEqual(model.sidebar.unread(of: .smart(.trash)), 0, "zero counts are hidden by the row")
        XCTAssertEqual(SmartMailboxText.title(of: .allInboxes), "All inboxes")
    }

    /// An account row shows that account's inbox; its count is the inbox's unread.
    func testAccountRowSelectsItsInbox() async {
        let model: AppModel = await makeModel(makeService())
        XCTAssertEqual(model.sidebar.sections.map(\.account.id), [1, 2])
        XCTAssertEqual(model.sidebar.unread(of: .account(id: 1)), 2)
        XCTAssertEqual(model.sidebar.unread(of: .account(id: 2)), 0)

        await model.select(.account(id: 2))

        XCTAssertEqual(model.sidebar.selection, .account(id: 2))
        XCTAssertEqual(model.list.source, .mailbox(id: 20))
        XCTAssertEqual(model.list.rows.map(\.id), [3])
        XCTAssertEqual(model.sidebar.title(of: .account(id: 2)), "work@example.com")
        XCTAssertEqual(model.sidebar.title(of: .account(id: 1)), "Personal")
    }

    /// Folders lists ordinary folders of all accounts, without starred-like ones.
    func testFoldersSection() async {
        let model: AppModel = await makeModel(makeService())
        XCTAssertEqual(model.sidebar.folders.map(\.mailbox.name), ["Receipts"])
        await model.select(.mailbox(id: 11))
        XCTAssertEqual(model.list.rows.map(\.id), [4])
    }

    /// Without folders the section is empty (and omitted by the view).
    func testNoFolders() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = await makeModel(service)
        XCTAssertTrue(model.sidebar.folders.isEmpty)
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

    /// The icons the app needs exist in the set.
    func testIconsUsedByTheAppExist() {
        let needed: [String] = [
            "inbox", "star", "draft", "send", "archive", "spam", "trash", "folder", "search", "sidebar", "compose",
            "paperclip", "reply", "reply-all", "forward", "x", "mail", "image", "markdown", "outbox", "alert", "user",
        ]
        for name in needed {
            XCTAssertNotNil(Icon(rawValue: name), name)
        }
        XCTAssertEqual(MailboxOrdering.icon(of: MailboxInfo(id: 1, accountId: 1, name: "Receipts", kind: .folder, total: 0, unread: 0)), .folder)
        XCTAssertEqual(AttachmentFormatting.icon(forMIME: "IMAGE/png"), .image)
        XCTAssertEqual(AttachmentFormatting.icon(forMIME: "application/pdf"), .draft)
    }
}
