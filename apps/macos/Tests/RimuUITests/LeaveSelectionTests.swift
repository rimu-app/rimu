import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Esc out of a selection of several rows: the cursor, the reading pane,
/// what a reply answers and what the next command acts on are one message.
@MainActor
final class LeaveSelectionTests: XCTestCase {
    /// An Inbox (10) with the conversations 7, 8 and 9, an Archive (11) and a Trash (12), one conversation open.
    ///
    /// - Parameter opened: The row to open.
    /// - Returns: The fake and the model.
    private func makeApp(opened: UInt64) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Trash", kind: .trash)
        service.addMessages([7, 8, 9], to: 10, read: true)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(opened)
        return (service, model)
    }

    /// Check that everything is about one message.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - model: The app.
    ///   - replies: Whether a reply answers it too.
    ///   - line: The caller's line.
    private func assertAgrees(on id: UInt64, _ model: AppModel, replies: Bool = true, line: UInt = #line) {
        XCTAssertTrue(model.list.multi.isEmpty, line: line)
        XCTAssertEqual(model.list.selectedID, id, "the highlight", line: line)
        XCTAssertEqual(model.reader.state.row?.id, id, "the reading pane", line: line)
        XCTAssertEqual(model.commandTarget().row?.id, id, "the next command", line: line)
        XCTAssertNil(model.commandTarget().selection, line: line)
        guard replies else {
            return
        }
        guard case .conversation(let place) = model.replyOrigin() else {
            return XCTFail("a reply has a conversation to answer", line: line)
        }
        XCTAssertEqual(place.threadID, Int64(id), "a reply", line: line)
    }

    /// After ⇧j and after ⇧k, one row or two, Esc goes back to the open conversation.
    func testBothDirections() async {
        let (_, down) = await makeApp(opened: 7)
        await down.perform(.extendSelectionDown)
        XCTAssertEqual(down.list.selectedID, 8)
        await down.perform(.clearSearch)
        assertAgrees(on: 7, down)
        await down.perform(.extendSelectionDown)
        await down.perform(.extendSelectionDown)
        await down.perform(.clearSearch)
        assertAgrees(on: 7, down)
        let (_, up) = await makeApp(opened: 9)
        await up.perform(.extendSelectionUp)
        await up.perform(.clearSearch)
        assertAgrees(on: 9, up)
    }

    /// Esc and at once Delete, as keys give them: what was open goes, nothing else.
    func testAnActionRightAfterEscape() async {
        let (service, model) = await makeApp(opened: 7)
        await model.perform(.extendSelectionDown)
        let escape: Task<Void, Never> = model.start(.clearSearch)
        await Task.yield()
        let delete: Task<Void, Never> = model.start(.trash)
        await escape.value
        await delete.value
        XCTAssertEqual(service.ids(in: 10), [8, 9])
    }

    /// The same with the second key pressed before the first one's task ran,
    /// for a command, a reply and a second Esc, which does not end the search.
    func testAnActionBeforeEscapeRan() async {
        let (service, model) = await makeApp(opened: 7)
        await model.perform(.extendSelectionDown)
        let escape: Task<Void, Never> = model.start(.clearSearch)
        let delete: Task<Void, Never> = model.start(.trash)
        await escape.value
        await delete.value
        XCTAssertEqual(service.ids(in: 10), [8, 9])

        let (_, answering) = await makeApp(opened: 7)
        await answering.perform(.extendSelectionDown)
        let left: Task<Void, Never> = answering.start(.clearSearch)
        assertAgrees(on: 7, answering)
        await left.value
        assertAgrees(on: 7, answering)

        let (found, searching) = await makeApp(opened: 7)
        found.setSearchHits("mail", [7, 8, 9])
        await searching.applySearch("mail")
        await searching.open(7)
        await searching.perform(.extendSelectionDown)
        await searching.start(.clearSearch).value
        XCTAssertTrue(searching.list.isSearch, "Esc only left the selection")
        assertAgrees(on: 7, searching, replies: false)
    }

    /// The same when the open conversation left the list: the command takes the cursor's row, which opens.
    func testAnActionBeforeEscapeRanWithTheOpenRowGone() async {
        let (service, model) = await makeApp(opened: 7)
        await model.perform(.extendSelectionDown)
        await model.perform(.extendSelectionDown)
        _ = try? service.archive(mailboxId: 10, messageId: 7)
        await model.list.reload()
        let escape: Task<Void, Never> = model.start(.clearSearch)
        let delete: Task<Void, Never> = model.start(.trash)
        await escape.value
        await delete.value
        XCTAssertEqual(service.ids(in: 10), [8])
    }

    /// Esc while the conversation opened before the selection still loads.
    func testWhileTheReaderLoads() async {
        let (_, model) = await makeApp(opened: 9)
        let opening: Task<Void, Never> = Task { await model.open(7) }
        while model.reader.state.row?.id != 7 {
            await Task.yield()
        }
        await model.perform(.extendSelectionDown)
        await model.perform(.clearSearch)
        assertAgrees(on: 7, model)
        await opening.value
        assertAgrees(on: 7, model)
    }

    /// When the open conversation left the list the cursor's row opens.
    func testTheOpenRowIsGone() async {
        let (service, model) = await makeApp(opened: 7)
        await model.perform(.extendSelectionDown)
        await model.perform(.extendSelectionDown)
        _ = try? service.archive(mailboxId: 10, messageId: 7)
        await model.list.reload()
        await model.perform(.clearSearch)
        assertAgrees(on: 9, model)
    }
}
