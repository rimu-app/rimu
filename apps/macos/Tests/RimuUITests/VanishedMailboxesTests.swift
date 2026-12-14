import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Records what a sidebar hands to `onMailboxesVanished`.
@MainActor
private final class VanishedRecorder {
    /// The sets handed on, in order.
    var seen: [Set<Int64>] = []
}

/// Which mailboxes a sidebar reload reads as gone (`VanishedMailboxes`,
/// `SidebarModel.expectRename`): dropped ones, an id under another account
/// or another name, and never a folder the app is renaming itself.
@MainActor
final class VanishedMailboxesTests: XCTestCase {
    /// A Gmail account 1 with inbox 10, labels 12 "Clients" and 13
    /// "Clients/Acme", and an account 2 with inbox 20.
    ///
    /// - Returns: The fake, a loaded sidebar and what it hands on.
    private func makeSidebar() async -> (FakeMailService, SidebarModel, VanishedRecorder) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 12, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        let sidebar: SidebarModel = SidebarModel(service: service)
        let recorder: VanishedRecorder = VanishedRecorder()
        sidebar.onMailboxesVanished = { vanished in recorder.seen.append(vanished.ids) }
        await sidebar.load()
        return (service, sidebar, recorder)
    }

    /// A section with other mailboxes.
    ///
    /// - Parameters:
    ///   - section: The section.
    ///   - mailboxes: Its mailboxes instead.
    /// - Returns: The new section.
    private func replacing(_ section: AccountSection, with mailboxes: [MailboxInfo]) -> AccountSection {
        AccountSection(account: section.account, mailboxes: mailboxes)
    }

    /// Gone, moved to another account and renamed outside the app all
    /// count, each with its former account; unchanged mailboxes do not.
    func testBetween() async throws {
        let (_, sidebar, recorder) = await makeSidebar()
        XCTAssertEqual(recorder.seen, [], "the first load has nothing to compare")
        let old: [AccountSection] = sidebar.sections
        let work: AccountSection = try XCTUnwrap(old.first { $0.id == 1 })
        let home: AccountSection = try XCTUnwrap(old.first { $0.id == 2 })
        let inbox: MailboxInfo = try XCTUnwrap(work.inbox)

        XCTAssertTrue(VanishedMailboxes.between(old: old, new: old).isEmpty)

        let renamed: MailboxInfo = MailboxInfo(id: 12, accountId: 1, name: "Customers", kind: .folder, total: 0, unread: 0)
        let elsewhere: MailboxInfo = MailboxInfo(id: 13, accountId: 2, name: "Clients/Acme", kind: .folder, total: 0, unread: 0)
        let new: [AccountSection] = [
            replacing(work, with: [inbox, renamed]), replacing(home, with: home.mailboxes + [elsewhere]),
        ]
        let vanished: VanishedMailboxes = VanishedMailboxes.between(old: old, new: new)
        XCTAssertEqual(vanished.owners, [12: 1, 13: 1])
        XCTAssertEqual(vanished.accounts, [1])

        let expected: ExpectedRename = ExpectedRename(accountID: 1, oldName: "Clients", newName: "Customers", delimiter: "/")
        let moved: MailboxInfo = MailboxInfo(id: 13, accountId: 1, name: "Customers/Acme", kind: .folder, total: 0, unread: 0)
        let afterRename: [AccountSection] = [replacing(work, with: [inbox, renamed, moved]), home]
        XCTAssertTrue(
            VanishedMailboxes.between(old: old, new: afterRename, renames: [expected]).isEmpty,
            "the app's own rename keeps the folder and the one under it")
    }

    /// A rename the app is making: reads before, during and after it see no
    /// folder going; once it is over, another name change of the same id does.
    func testRenameInFlight() async throws {
        let (service, sidebar, recorder) = await makeSidebar()
        let token: UUID = sidebar.expectRename(accountID: 1, from: "Clients", to: "Customers", delimiter: "/")
        await sidebar.load()
        XCTAssertEqual(recorder.seen, [], "a read before the server renamed it")

        _ = try service.renameMailbox(accountId: 1, secret: "pw", mailboxId: 12, name: "Customers")
        await sidebar.load()
        XCTAssertEqual(recorder.seen, [], "a read after the server renamed it, before the app heard back")

        sidebar.finishRename(token, newName: "Customers")
        await sidebar.load()
        XCTAssertEqual(recorder.seen, [])

        service.removeMailbox(id: 13)
        service.addMailbox(id: 13, accountID: 1, name: "Customers/Other", kind: .folder)
        await sidebar.load()
        XCTAssertEqual(recorder.seen, [[13]], "the rename is forgotten: the id now names another folder")
    }

    /// A failed rename is forgotten at once.
    func testFailedRenameIsForgotten() async {
        let (service, sidebar, recorder) = await makeSidebar()
        let token: UUID = sidebar.expectRename(accountID: 1, from: "Clients", to: "Customers", delimiter: "/")
        sidebar.finishRename(token, newName: nil)
        service.removeMailbox(id: 12)
        service.addMailbox(id: 12, accountID: 1, name: "Customers", kind: .folder)
        await sidebar.load()
        XCTAssertEqual(recorder.seen, [[12]])
    }

    /// A mailbox that went is handed on once, not again by the next load.
    func testHandedOnOnce() async {
        let (service, sidebar, recorder) = await makeSidebar()
        service.removeMailbox(id: 13)
        await sidebar.load()
        await sidebar.load()
        XCTAssertEqual(recorder.seen, [[13]])
    }
}
