import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A list refresh whose read overlaps a local change (archive, star) must
/// not show the rows as they were before the change.
@MainActor
final class StaleListReloadTests: XCTestCase {
    /// A fake with one account and an inbox holding messages 1...3.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages([1, 2, 3], to: 10, read: true)
        return service
    }

    /// A list over the fake showing the inbox.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The loaded list.
    private func makeList(_ service: FakeMailService) async -> MessageListModel {
        let list: MessageListModel = MessageListModel(service: service)
        await list.show(.mailbox(id: 10))
        return list
    }

    /// Start a reload and wait until its read was taken and is being held.
    ///
    /// - Parameters:
    ///   - list: The list.
    ///   - service: The fake.
    /// - Returns: The running reload.
    private func startHeldReload(_ list: MessageListModel, _ service: FakeMailService) async throws -> Task<Void, Never> {
        service.listHold.holdNext()
        let reloading: Task<Void, Never> = Task { await list.reload() }
        while !service.listHold.isHolding {
            try await Task.sleep(for: .milliseconds(1))
        }
        return reloading
    }

    /// How many times the fake was asked for the inbox's conversations.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The count.
    private func reads(_ service: FakeMailService) -> Int {
        service.calls.filter { $0 == "mailboxConversations" }.count
    }

    /// A message archived while a refresh was reading stays out of the
    /// list, and the list is read again after the archive.
    func testARowArchivedDuringARefreshStaysGone() async throws {
        let service: FakeMailService = makeService()
        let list: MessageListModel = await makeList(service)
        XCTAssertEqual(Set(list.rows.map(\.id)), [1, 2, 3])
        let before: Int = reads(service)

        let reloading: Task<Void, Never> = try await startHeldReload(list, service)
        _ = try service.archive(mailboxId: 10, messageId: 2)
        list.remove(2)
        service.addMessages([4], to: 10, read: false)
        service.listHold.release()
        await reloading.value

        XCTAssertEqual(Set(list.rows.map(\.id)), [1, 3, 4], "the archived row is gone and what the refresh was for shows")
        XCTAssertEqual(reads(service) - before, 2, "the overlapped read is dropped and one more is made")
    }

    /// A star set while a refresh was reading is not shown as unset.
    func testARowStarredDuringARefreshStaysStarred() async throws {
        let service: FakeMailService = makeService()
        let list: MessageListModel = await makeList(service)

        let reloading: Task<Void, Never> = try await startHeldReload(list, service)
        _ = try service.setStarred(mailboxId: 10, messageId: 2, starred: true)
        list.update(2) { $0.isStarred = true }
        service.listHold.release()
        await reloading.value

        XCTAssertEqual(list.rows.first { $0.id == 2 }?.isStarred, true)
    }

    /// A refresh that started earlier and finishes after a later one does
    /// not replace the later one's rows.
    func testAnEarlierRefreshFinishingLastIsDropped() async throws {
        let service: FakeMailService = makeService()
        let list: MessageListModel = await makeList(service)

        let early: Task<Void, Never> = try await startHeldReload(list, service)
        _ = try service.archive(mailboxId: 10, messageId: 2)
        await list.reload()
        XCTAssertEqual(Set(list.rows.map(\.id)), [1, 3])
        service.listHold.release()
        await early.value

        XCTAssertEqual(Set(list.rows.map(\.id)), [1, 3])
    }

    /// A refresh with no change in between reads once.
    func testAnUndisturbedRefreshReadsOnce() async throws {
        let service: FakeMailService = makeService()
        let list: MessageListModel = await makeList(service)
        let before: Int = reads(service)

        await list.reload()

        XCTAssertEqual(reads(service) - before, 1)
    }
}
