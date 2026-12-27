import CoreGraphics
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// What a search result says about where its message is.
@MainActor
final class ResultFolderTests: XCTestCase {
    /// An account whose mailboxes have the ids 1, 2, … in the order given.
    ///
    /// - Parameters:
    ///   - usesLabels: Whether it is a Gmail account.
    ///   - delimiter: What the server puts between a folder's parents.
    ///   - mailboxes: Their server names and kinds.
    /// - Returns: The account as the sidebar has it.
    private func account(
        usesLabels: Bool = false, delimiter: String? = nil, _ mailboxes: [(String, MailboxKind)]
    ) -> AccountSection {
        let account: AccountInfo = AccountInfo(
            id: 1, email: "w@example.com", username: "w@example.com", displayName: "Work", signature: "", canSync: true,
            auth: .password, usesLabels: usesLabels, addresses: [])
        let infos: [MailboxInfo] = mailboxes.enumerated().map { index, mailbox in
            MailboxInfo(
                id: Int64(index + 1), accountId: 1, name: mailbox.0, kind: mailbox.1, total: 0, unread: 0, delimiter: delimiter)
        }
        return AccountSection(account: account, mailboxes: MailboxOrdering.sorted(infos))
    }

    /// A Gmail account: 1 Inbox, 2 All Mail, 3 Sent, 4 Drafts, 5 Trash, 6 Spam, 7 Starred,
    /// 8 Important, 9 Receipts, 10 Clients/Acme, 11 Clients.
    private var gmail: AccountSection {
        account(
            usesLabels: true,
            [
                ("INBOX", .inbox), ("[Gmail]/All Mail", .all), ("[Gmail]/Sent Mail", .sent), ("[Gmail]/Drafts", .drafts),
                ("[Gmail]/Trash", .trash), ("[Gmail]/Spam", .junk), ("[Gmail]/Starred", .folder), ("[Gmail]/Important", .folder),
                ("Receipts", .folder), ("Clients/Acme", .folder), ("Clients", .folder),
            ])
    }

    /// Elsewhere a folder has the sidebar's name and icon, and any other folder its last part.
    func testAFolderIsNamedAsInTheSidebar() {
        let work: AccountSection = account([
            ("INBOX", .inbox), ("Old", .archive), ("Sent Items", .sent), ("Drafts", .drafts), ("Junk E-mail", .junk),
            ("Deleted Items", .trash), ("Clients/Acme", .folder),
        ])
        let expected: [(String, String, Icon)] = [
            ("Inbox", "Inbox", .inbox), ("Archive", "Archive", .archive), ("Sent", "Sent", .send), ("Drafts", "Drafts", .draft),
            ("Spam", "Spam", .spam), ("Trash", "Trash", .trash), ("Acme", "Clients / Acme", .folder),
        ]
        for (index, (text, title, icon)) in expected.enumerated() {
            let folder: ResultFolder? = ResultFolder.of([Int64(index + 1)], in: work)
            XCTAssertEqual(folder?.texts, [text])
            XCTAssertEqual(folder?.title, title)
            XCTAssertEqual(folder?.icon, icon, text)
        }
    }

    /// The last part is split at the server's own delimiter.
    func testAFolderOnADotServer() {
        let work: AccountSection = account(delimiter: ".", [("INBOX", .inbox), ("Clients.A/B", .folder)])
        XCTAssertEqual(ResultFolder.of([2], in: work)?.texts, ["A/B"])
        XCTAssertEqual(ResultFolder.of([2], in: work)?.title, "Clients / A/B")
    }

    /// Folders of one account with different delimiters: each is split at its own, also in full.
    func testFoldersWithDifferentDelimiters() {
        let account: AccountInfo = account([]).account
        let infos: [MailboxInfo] = [("A/B", "/"), ("Shared.A/B", ".")].enumerated().map { index, folder in
            MailboxInfo(
                id: Int64(index + 1), accountId: 1, name: folder.0, kind: .folder, total: 0, unread: 0, delimiter: folder.1)
        }
        for mailboxes in [infos, infos.reversed()] {
            let work: AccountSection = AccountSection(account: account, mailboxes: mailboxes)
            XCTAssertEqual(ResultFolder.of([2], in: work)?.texts, ["A/B"])
            XCTAssertEqual(ResultFolder.of([2], in: work)?.title, "Shared / A/B")
            XCTAssertEqual(ResultFolder.of([1], in: work)?.title, "A / B")
        }
    }

    /// With an archive folder in the account, mail that only All Mail has is not archived: `in:archive` does not find it.
    func testAllMailBesideAnArchive() {
        for usesLabels in [false, true] {
            let work: AccountSection = account(
                usesLabels: usesLabels, [("INBOX", .inbox), ("Archive", .archive), ("All Mail", .all)])
            XCTAssertEqual(ResultFolder.of([3], in: work)?.texts, ["All Mail"])
            XCTAssertEqual(ResultFolder.of([2, 3], in: work)?.title, "Archive")
            XCTAssertEqual(ResultFolder.of([1, 3], in: work)?.title, "Inbox")
        }
        let without: AccountSection = account([("INBOX", .inbox), ("All Mail", .all)])
        XCTAssertEqual(ResultFolder.of([2], in: without)?.title, "Archive")
    }

    /// A Gmail label of the user's named like a system view is a label all the same.
    func testALabelNamedLikeASystemView() {
        let section: AccountSection = account(
            usesLabels: true,
            [("INBOX", .inbox), ("[Gmail]/All Mail", .all), ("[Gmail]/Starred", .folder), ("Clients/Flagged", .folder), ("Starred", .folder)])
        let folder: ResultFolder? = ResultFolder.of([1, 2, 3, 4], in: section)
        XCTAssertEqual(folder?.texts, ["Inbox, Flagged", "Inbox +1"])
        XCTAssertEqual(folder?.title, "Inbox, Clients / Flagged")
        XCTAssertEqual(ResultFolder.of([4], in: section)?.title, "Clients / Flagged")
        XCTAssertEqual(ResultFolder.of([4], in: section)?.icon, .tag)
        XCTAssertEqual(ResultFolder.of([2, 5], in: section)?.title, "Archive, Starred")
    }

    /// Elsewhere too a folder inside another one is named in full, whatever
    /// its own name is; at the top it is the sidebar's "Starred".
    func testAFolderNamedLikeAStarredView() {
        for delimiter in ["/", "."] {
            let work: AccountSection = account(
                delimiter: delimiter,
                [
                    ("INBOX", .inbox), ("Clients\(delimiter)Flagged", .folder), ("Clients\(delimiter)Starred", .folder),
                    ("Flagged", .folder),
                ])
            XCTAssertEqual(ResultFolder.of([2], in: work)?.texts, ["Flagged"], delimiter)
            XCTAssertEqual(ResultFolder.of([2], in: work)?.title, "Clients / Flagged", delimiter)
            XCTAssertEqual(ResultFolder.of([3], in: work)?.title, "Clients / Starred", delimiter)
            XCTAssertEqual(ResultFolder.of([1, 2], in: work)?.title, "Inbox, Clients / Flagged", delimiter)
            XCTAssertEqual(ResultFolder.of([4], in: work)?.title, "Starred", delimiter)
        }
    }

    /// Copies in several folders: the first in sidebar order, and the others like labels.
    func testSeveralCopiesOutsideGmail() {
        let work: AccountSection = account([("Plans", .folder), ("INBOX", .inbox), ("Archive", .archive), ("All", .all)])
        XCTAssertEqual(ResultFolder.of([1, 2], in: work)?.texts, ["Inbox, Plans", "Inbox +1"])
        XCTAssertEqual(ResultFolder.of([1, 2, 3], in: work)?.title, "Inbox, Archive, Plans")
        XCTAssertEqual(ResultFolder.of([1, 4], in: work)?.title, "Plans", "All lists what the others hold")
        XCTAssertEqual(ResultFolder.of([4], in: work)?.title, "All Mail")
    }

    /// On Gmail one place is said, and "All Mail" never.
    func testThePlaceOnGmail() {
        let expected: [([Int64], String, Icon)] = [
            ([1, 2], "Inbox", .inbox), ([1, 2, 3], "Inbox", .inbox), ([2, 3], "Sent", .send), ([2, 4], "Drafts", .draft),
            ([5], "Trash", .trash), ([6], "Spam", .spam), ([2], "Archive", .archive), ([2, 7, 8], "Archive", .archive),
        ]
        for (mailboxes, title, icon) in expected {
            let folder: ResultFolder? = ResultFolder.of(mailboxes, in: gmail)
            XCTAssertEqual(folder?.title, title, "\(mailboxes)")
            XCTAssertEqual(folder?.icon, icon, "\(mailboxes)")
        }
    }

    /// The labels follow the place in sidebar order: a parent, what is under it, then the next.
    func testLabelsOnGmail() {
        XCTAssertEqual(ResultFolder.of([2, 10], in: gmail)?.texts, ["Archive, Acme", "Archive +1"])
        XCTAssertEqual(ResultFolder.of([2, 10], in: gmail)?.title, "Archive, Clients / Acme")
        let several: ResultFolder? = ResultFolder.of([1, 2, 7, 8, 9, 10, 11], in: gmail)
        XCTAssertEqual(several?.texts, ["Inbox, Clients +2", "Inbox, Acme +2", "Inbox, Receipts +2", "Inbox +3"])
        XCTAssertEqual(several?.title, "Inbox, Clients, Clients / Acme, Receipts")
    }

    /// A label alone has the tag: nothing else says where the message is.
    func testALabelAlone() {
        let folder: ResultFolder? = ResultFolder.of([9], in: gmail)
        XCTAssertEqual(folder?.texts, ["Receipts"])
        XCTAssertEqual(folder?.icon, .tag)
    }

    /// A message in no folder, or in one the sidebar does not know, says nothing.
    func testNoFolder() {
        XCTAssertNil(ResultFolder.of([], in: gmail))
        XCTAssertNil(ResultFolder.of([99], in: gmail))
        XCTAssertNil(ResultFolder.of([7], in: gmail), "Starred is a view of mail that is elsewhere")
    }

    // MARK: The row

    /// The folder takes what it needs up to 40% of the line, and the subject the rest but the gap.
    func testTheShareOfTheLine() {
        let short: (subject: CGFloat, folder: CGFloat) = ResultSubjectLayout.widths(line: 340, folder: 45, gap: 10)
        XCTAssertEqual(short.subject, 285)
        XCTAssertEqual(short.folder, 45)
        let long: (subject: CGFloat, folder: CGFloat) = ResultSubjectLayout.widths(line: 240, folder: 200, gap: 10)
        XCTAssertEqual(long.folder, 96)
        XCTAssertEqual(long.subject, 134)
        XCTAssertEqual(ResultSubjectLayout.widths(line: 5, folder: 45, gap: 10).subject, 0)
    }

    /// The text a folder shows in a width.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - width: The width it is offered.
    /// - Returns: The text.
    private func shown(_ folder: ResultFolder, width: CGFloat) async throws -> String? {
        let host: NSHostingView = NSHostingView(
            rootView: ResultFolderView(folder: folder, color: .primary).frame(width: width))
        let elements: [NSObject] = try await HostedAccessibility.open(host, size: CGSize(width: width, height: 40), in: self)
        let texts: Set<String> = Set(folder.texts)
        return elements.compactMap { $0.spokenLabel ?? $0.spokenValue as? String }.first { texts.contains($0) }
    }

    /// Narrower, the label becomes a number; a label that is too long gives way to a shorter one first.
    func testWhatFits() async throws {
        let several: ResultFolder = try XCTUnwrap(ResultFolder.of([1, 2, 9, 10, 11], in: gmail))
        let wide: String? = try await shown(several, width: 136)
        XCTAssertEqual(wide, "Inbox, Clients +2")
        let narrow: String? = try await shown(several, width: 70)
        XCTAssertEqual(narrow, "Inbox +3")
        let labels: AccountSection = account(
            usesLabels: true, [("INBOX", .inbox), ("A label with a very long name", .folder), ("Tax", .folder)])
        let long: ResultFolder = try XCTUnwrap(ResultFolder.of([1, 2, 3], in: labels))
        let shorter: String? = try await shown(long, width: 100)
        XCTAssertEqual(shorter, "Inbox, Tax +1")
    }

    /// Two labels with the same last part say the same in the row: it is offered once, wide and
    /// narrow, and both are in the tooltip.
    func testTwoLabelsWithTheSameLastPart() async throws {
        let section: AccountSection = account(
            usesLabels: true, [("INBOX", .inbox), ("Clients/Tax", .folder), ("Personal/Tax", .folder)])
        let folder: ResultFolder = try XCTUnwrap(ResultFolder.of([1, 2, 3], in: section))
        let wide: String? = try await shown(folder, width: 220)
        XCTAssertEqual(wide, "Inbox, Tax +1")
        let narrow: String? = try await shown(folder, width: 70)
        XCTAssertEqual(narrow, "Inbox +2")
        XCTAssertEqual(folder.texts, ["Inbox, Tax +1", "Inbox +2"])
        XCTAssertEqual(folder.title, "Inbox, Clients / Tax, Personal / Tax")
    }

    /// VoiceOver reads the folder in full, after the time; the row is as high as without one.
    func testTheRowReadsTheFolderAndKeepsItsHeight() async throws {
        let folder: ResultFolder = try XCTUnwrap(ResultFolder.of([2, 10], in: gmail))
        let row: MessageRow = FakeMailService.row(id: 1, read: true)
        let label: String = RowAccessibility.label(for: row, account: nil, folder: folder.title)
        XCTAssertTrue(label.hasSuffix(", Archive, Clients / Acme"), label)
        let host: NSHostingView = NSHostingView(
            rootView: MessageRowView(row: row, isSelected: false, isSearchResult: true, folder: folder, accountIndex: nil)
                .frame(width: 264))
        let elements: [NSObject] = try await HostedAccessibility.open(host, size: CGSize(width: 264, height: 120), in: self)
        XCTAssertEqual(elements.filter { $0.spokenLabel == label }.count, 1, "\(elements.compactMap(\.spokenLabel))")
        for (snippet, height) in [(true, 76.0), (false, 58.0)] {
            let view: NSHostingView = NSHostingView(
                rootView: MessageRowView(
                    row: row, isSelected: false, isSearchResult: true, folder: folder, accountIndex: nil, showsSnippet: snippet)
                    .frame(width: 264))
            XCTAssertEqual(view.fittingSize.height, height)
        }
    }
}
