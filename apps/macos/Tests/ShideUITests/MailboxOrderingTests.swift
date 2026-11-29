import ShideCore
import XCTest

@testable import ShideUI

/// Sidebar order, names and symbols of mailboxes.
final class MailboxOrderingTests: XCTestCase {
    /// A mailbox fixture.
    ///
    /// - Parameters:
    ///   - id: Mailbox id.
    ///   - name: Server name.
    ///   - kind: Special purpose.
    /// - Returns: The mailbox.
    private func mailbox(_ id: Int64, _ name: String, _ kind: MailboxKind) -> MailboxInfo {
        MailboxInfo(id: id, accountId: 1, name: name, kind: kind, total: 0, unread: 0)
    }

    /// Gmail's folders come out as Inbox, Starred, Drafts, Sent, Archive, All Mail, Spam, Trash, then folders.
    func testGmailOrdering() {
        let input: [MailboxInfo] = [
            mailbox(8, "[Gmail]/Trash", .trash),
            mailbox(2, "[Gmail]/All Mail", .all),
            mailbox(6, "[Gmail]/Spam", .junk),
            mailbox(3, "[Gmail]/Drafts", .drafts),
            mailbox(4, "[Gmail]/Important", .folder),
            mailbox(9, "Archive", .archive),
            mailbox(5, "[Gmail]/Sent Mail", .sent),
            mailbox(7, "[Gmail]/Starred", .folder),
            mailbox(10, "Receipts", .folder),
            mailbox(1, "INBOX", .inbox),
        ]

        let names: [String] = MailboxOrdering.sorted(input).map(MailboxOrdering.displayName(of:))

        XCTAssertEqual(
            names,
            ["Inbox", "Starred", "Drafts", "Sent Mail", "Archive", "All Mail", "Spam", "Trash", "Important", "Receipts"]
        )
        let titles: [String] = MailboxOrdering.sorted(input).map(MailboxOrdering.sidebarTitle(of:))
        XCTAssertEqual(
            titles,
            ["Inbox", "Starred", "Drafts", "Sent", "Archive", "All Mail", "Spam", "Trash", "[Gmail]/Important", "Receipts"]
        )
    }

    /// Every kind has a rank and a symbol (exhaustiveness guard).
    func testEveryKindIsHandled() {
        let kinds: [MailboxKind] = [.inbox, .sent, .drafts, .trash, .junk, .archive, .all, .folder]
        let ranks: Set<Int> = Set(kinds.map { MailboxOrdering.rank(of: mailbox(1, "x", $0)) })
        XCTAssertEqual(ranks.count, kinds.count)
        for kind in kinds {
            XCTAssertFalse(MailboxOrdering.icon(of: mailbox(1, "x", kind)).geometry.lines.paths.isEmpty)
        }
    }

    /// Names show the last path component.
    func testDisplayNames() {
        XCTAssertEqual(MailboxOrdering.displayName(of: mailbox(1, "INBOX", .inbox)), "Inbox")
        XCTAssertEqual(MailboxOrdering.displayName(of: mailbox(1, "Work/Clients/Acme", .folder)), "Acme")
        XCTAssertEqual(MailboxOrdering.displayName(of: mailbox(1, "Plain", .folder)), "Plain")
        XCTAssertTrue(MailboxOrdering.isStarredLike(mailbox(1, "Flagged", .folder)))
    }

    /// Folder titles are the server names, minus Gmail's system prefix.
    func testFolderTitleKeepsServerNameWithoutGmailPrefix() {
        XCTAssertEqual(MailboxOrdering.folderTitle(of: "Clients/Acme"), "Clients/Acme")
        XCTAssertEqual(MailboxOrdering.folderTitle(of: "[Gmail]/Important"), "Important")
        XCTAssertEqual(MailboxOrdering.folderTitle(of: "[Google Mail]/Important"), "Important")
    }
}
