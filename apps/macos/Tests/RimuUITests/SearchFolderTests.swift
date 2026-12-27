import RimuCore
import XCTest

@testable import RimuUI

/// The folder on each search result follows what the user does with it.
@MainActor
final class SearchFolderTests: XCTestCase {
    /// A Gmail account and another one, with the results of "mail" on screen:
    /// 1 in Gmail's Inbox, 2 in its All Mail, 3 in the other account's Inbox.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "g@example.com", displayName: "Home", usesLabels: true)
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "[Gmail]/All Mail", kind: .all)
        service.addMailbox(id: 12, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Receipts", kind: .folder)
        service.addAccount(id: 2, email: "w@example.com", displayName: "Work")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Archive", kind: .archive)
        service.addMailbox(id: 22, accountID: 2, name: "Plans", kind: .folder)
        service.addMessages([1], to: 10, read: true)
        service.addMessages([1, 2], to: 11, read: true)
        service.addMessages([3], to: 20, read: true)
        service.setSearchHits("mail", [1, 2, 3], in: .plain)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)))
        await model.loadInitialState()
        await model.applySearch("mail")
        return (service, model)
    }

    /// What the listed rows say about their folders, in full.
    ///
    /// - Parameter model: The app.
    /// - Returns: One text per row.
    private func folders(_ model: AppModel) -> [String?] {
        model.list.rows.map { model.sidebar.folder(of: $0)?.title }
    }

    /// Archive turns Inbox into Archive at once, while the server has not confirmed it; Undo turns it back.
    func testArchiveAndUndo() async {
        let (_, model) = await makeApp()
        XCTAssertEqual(folders(model), ["Inbox", "Archive", "Inbox"])
        await model.open(3)
        await model.perform(.archive)
        XCTAssertEqual(folders(model), ["Inbox", "Archive", "Archive"])
        XCTAssertNil(model.list.rows[2].mailboxId, "the server has not confirmed where it is")
        XCTAssertEqual(model.sidebar.section(of: model.list.rows[2])?.id, 2, "its account is known all the same")
        await model.perform(.undo)
        XCTAssertEqual(folders(model), ["Inbox", "Archive", "Inbox"])

        await model.open(1)
        await model.perform(.archive)
        XCTAssertEqual(folders(model), ["Archive", "Archive", "Inbox"])
        await model.perform(.undo)
        XCTAssertEqual(folders(model), ["Inbox", "Archive", "Inbox"])
    }

    /// A move to a folder says that folder.
    func testMove() async throws {
        let (_, model) = await makeApp()
        await model.open(3)
        await model.perform(.move)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.mailboxID == 22 })))
        XCTAssertEqual(folders(model), ["Inbox", "Archive", "Plans"])
        await model.perform(.undo)
        XCTAssertEqual(folders(model), ["Inbox", "Archive", "Inbox"])
    }

    /// Label or unlabel the open row with the picker.
    ///
    /// - Parameters:
    ///   - label: The label.
    ///   - model: The app.
    private func toggle(_ label: Int64, in model: AppModel) async throws {
        await model.perform(.label)
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        await model.choose(.destination(try XCTUnwrap(picker.destinations.first { $0.mailboxID == label })))
    }

    /// A label is added to the row, taken off it, and follows Undo; the row stays open.
    func testLabels() async throws {
        let (_, model) = await makeApp()
        await model.open(2)
        try await toggle(12, in: model)
        XCTAssertEqual(folders(model), ["Inbox", "Archive, Clients / Acme", "Inbox"])
        XCTAssertEqual(model.list.selectedID, 2)
        try await toggle(13, in: model)
        XCTAssertEqual(folders(model)[1], "Archive, Clients / Acme, Receipts")
        await model.perform(.undo)
        XCTAssertEqual(folders(model)[1], "Archive, Clients / Acme")
        try await toggle(12, in: model)
        XCTAssertEqual(folders(model)[1], "Archive")
        await model.perform(.undo)
        XCTAssertEqual(folders(model)[1], "Archive, Clients / Acme")
    }

    /// Labels are in the user's own order, as the chips above the open message are.
    func testLabelsFollowTheOwnOrder() async throws {
        let (service, model) = await makeApp()
        service.addMailbox(id: 14, accountID: 1, name: "Clients/Zoo", kind: .folder)
        service.addMessages([2], to: 12, read: true)
        service.addMessages([2], to: 13, read: true)
        service.addMessages([2], to: 14, read: true)
        await model.sidebar.load()
        await model.applySearch("mail")
        XCTAssertEqual(folders(model)[1], "Archive, Clients / Acme, Clients / Zoo, Receipts")
        model.sidebar.setLabelOrder(LabelOrder(levels: ["": ["Receipts", "Clients"], "Clients": ["Zoo", "Acme"]]), account: 1)
        XCTAssertEqual(folders(model)[1], "Archive, Receipts, Clients / Zoo, Clients / Acme")
        XCTAssertEqual(model.sidebar.folder(of: model.list.rows[1])?.texts.first, "Archive, Receipts +2")
        await model.open(2)
        await model.loadLabels(for: model.list.rows[1])
        XCTAssertEqual(model.labelChips(for: model.list.rows[1]), ["Receipts", "Clients / Zoo", "Clients / Acme"])
    }

    /// Mailbox lists have no folder to show: only a search reads it.
    func testMailboxListsShowNone() async {
        let (_, model) = await makeApp()
        await model.clearSearch()
        await model.select(.mailbox(id: 10))
        XCTAssertFalse(model.list.isSearch)
        XCTAssertEqual(model.list.rows.map(\.id), [1])
        XCTAssertEqual(folders(model), [nil])
    }
}
