import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// ⌘A in a list of several windows: every row or nothing new, whatever is
/// being fetched and whatever the user does meanwhile.
@MainActor
final class SelectAllTests: XCTestCase {
    /// Work's inbox (10) with five conversations, of which a window holds
    /// two, and Personal's (20) with two; Work's is shown.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: 10, read: true)
        service.addMessages([6, 7], to: 20, read: true)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            pageSize: 2,
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.selectMailbox(10)
        XCTAssertEqual(model.list.rows.count, 2)
        return (service, model)
    }

    /// Start something whose window is read and held.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - work: What reads the window.
    /// - Returns: The running work.
    private func held(_ service: FakeMailService, _ work: @escaping @MainActor () async -> Void) async throws -> Task<Void, Never> {
        service.listHold.holdNext()
        let task: Task<Void, Never> = Task { await work() }
        try await QuickReplyFixtures.waitUntil { service.listHold.isHolding }
        return task
    }

    /// The window scrolling fetches already is waited for, not taken for the end, and not read twice.
    func testItJoinsAWindowBeingFetched() async throws {
        let (service, model) = await makeApp()
        let before: Int = service.calls.filter { $0 == "mailboxConversations" }.count
        let scrolling: Task<Void, Never> = try await held(service) { await model.list.loadMore() }
        let selecting: Task<Void, Never> = Task { await model.perform(.selectAll) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.list.multi.isEmpty, "not the part that is there")
        service.listHold.release()
        await scrolling.value
        await selecting.value
        XCTAssertEqual(Set(model.list.selectedRows.map(\.id)), [1, 2, 3, 4, 5])
        XCTAssertEqual(service.calls.filter { $0 == "mailboxConversations" }.count - before, 2)
        XCTAssertTrue(model.showsBulkView)
    }

    /// Another folder or a search chosen while the rest loads: nothing is selected there.
    func testAnotherListMeanwhile() async throws {
        for command in ["folder", "search"] {
            for prefetches in [false, true] {
                let (service, model) = await makeApp()
                service.setSearchHits("budget", [6, 7])
                let first: Task<Void, Never> = try await held(service) {
                    prefetches ? await model.list.loadMore() : await model.perform(.selectAll)
                }
                let selecting: Task<Void, Never>? = prefetches ? Task { await model.perform(.selectAll) } : nil
                try await Task.sleep(for: .milliseconds(20))
                if command == "folder" {
                    await model.selectMailbox(20)
                } else {
                    await model.list.show(.search(query: "budget"))
                }
                service.listHold.release()
                await first.value
                await selecting?.value
                XCTAssertEqual(Set(model.list.rows.map(\.id)), [6, 7], command)
                XCTAssertTrue(model.list.multi.isEmpty, "\(command), prefetch: \(prefetches)")
            }
        }
    }

    /// A window that cannot be read leaves the selection as it was; the next ⌘A tries again.
    func testAWindowThatFails() async {
        let (service, model) = await makeApp()
        await model.toggleSelection(2)
        let selected: [UInt64] = model.list.selectedRows.map(\.id)
        service.failList(with: CocoaError(.fileReadUnknown))
        await model.perform(.selectAll)
        XCTAssertEqual(model.list.selectedRows.map(\.id), selected)
        XCTAssertNotNil(model.list.loadError)
        service.failList(with: nil)
        await model.perform(.selectAll)
        XCTAssertEqual(model.list.selectedRows.count, 5)
        XCTAssertNil(model.list.loadError)
    }
}
