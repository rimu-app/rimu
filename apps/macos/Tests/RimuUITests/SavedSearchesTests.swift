import AppKit
import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Saved searches through the app model over the fake service: saving the
/// open search, opening one from the sidebar, the right-click menu,
/// renaming, removing and undo (Figma "23 · Saved searches").
@MainActor
final class SavedSearchesTests: XCTestCase {
    /// A fake with one account, an inbox with messages 1...5 and hits for two queries.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages(Array(1...5), to: 10)
        service.setSearchHits("from:anna invoice", [4, 2])
        service.setSearchHits("invoice", [5, 4, 2])
        return service
    }

    /// A model over the fake, searching without debounce.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The loaded model.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// Type text with the caret at its end and wait for the search.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - model: The model.
    private func search(_ text: String, in model: AppModel) async {
        model.searchCaretReader = { text.utf16.count }
        model.updateSearch(text)
        await model.searchTask?.value
    }

    /// Search, then save the search under a name.
    ///
    /// - Parameters:
    ///   - query: The query.
    ///   - name: The name typed; `nil` keeps the name the field opened with.
    ///   - model: The model.
    private func save(_ query: String, as name: String?, in model: AppModel) async {
        await search(query, in: model)
        model.beginSavingSearch()
        if let name {
            model.savedSearches.editText = name
        }
        await model.commitSavedSearchEdit()
    }

    // MARK: Saving

    /// "Save search" shows for results of a search that is not saved, opens
    /// a new row holding the query, and Return stores it under the typed name.
    func testSavingTheOpenSearchUnderATypedName() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        XCTAssertFalse(model.showsSaveSearch, "no search on screen")
        XCTAssertEqual(model.unavailableReason(.saveSearch), "Search first")

        await search(" from:anna invoice ", in: model)
        XCTAssertTrue(model.showsSaveSearch)
        let reveals: Int = model.sidebarRevealRequest
        await model.perform(.saveSearch)
        XCTAssertEqual(model.savedSearches.edit, .new(query: "from:anna invoice", sort: .relevance))
        XCTAssertEqual(model.savedSearches.editText, "from:anna invoice", "the name starts as the query")
        XCTAssertEqual(model.sidebarRevealRequest, reveals + 1, "the sidebar is shown for naming")
        XCTAssertFalse(model.showsSaveSearch, "hidden while the row is being named")
        XCTAssertTrue(model.suspendsWindowShortcuts, "Return and Esc belong to the name field")
        XCTAssertTrue(service.savedSearchStore.all.isEmpty, "nothing is stored before Return")

        model.savedSearches.editText = "Anna invoices"
        await model.commitSavedSearchEdit()
        XCTAssertNil(model.savedSearches.edit)
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Anna invoices"])
        XCTAssertEqual(model.savedSearches.items.map(\.query), ["from:anna invoice"])
        XCTAssertEqual(model.activeSavedSearchID, model.savedSearches.items.first?.id, "its row is the selected one")
        XCTAssertFalse(model.showsSaveSearch, "the open search is saved now")
        XCTAssertEqual(model.unavailableReason(.saveSearch), "Already saved")
        XCTAssertEqual(model.focusRequest, .list)
        XCTAssertEqual(model.list.rows.map(\.id), [4, 2], "the results stay")
    }

    /// Esc gives the new row up; an emptied name is saved as the query.
    func testEscSavesNothingAndAnEmptyNameBecomesTheQuery() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await search("invoice", in: model)
        model.beginSavingSearch()
        model.cancelSavedSearchEdit()
        XCTAssertNil(model.savedSearches.edit)
        XCTAssertTrue(service.savedSearchStore.all.isEmpty)
        XCTAssertTrue(model.showsSaveSearch)

        model.beginSavingSearch()
        model.savedSearches.editText = "   "
        await model.commitSavedSearchEdit()
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["invoice"])
    }

    /// The same query in another order is a search of its own: the link
    /// comes back, saving adds a second row, and each row is selected only
    /// in its own order. The same query and order cannot be saved twice.
    func testTheSameQueryIsSavedOncePerSortOrder() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await save("invoice", as: "Invoices", in: model)
        let first: Int64 = model.savedSearches.items[0].id
        XCTAssertEqual(model.activeSavedSearchID, first)

        await model.chooseSort(.newestFirst)
        XCTAssertNil(model.activeSavedSearchID, "another order is not the saved search")
        XCTAssertTrue(model.showsSaveSearch)
        model.beginSavingSearch()
        XCTAssertEqual(model.savedSearches.edit, .new(query: "invoice", sort: .newestFirst))
        await model.commitSavedSearchEdit()
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Invoices", "invoice"], "equal queries, two rows")
        XCTAssertEqual(model.savedSearches.items.map(\.sort), [.relevance, .newestFirst])
        let second: Int64 = model.savedSearches.items[1].id
        XCTAssertEqual(model.activeSavedSearchID, second)

        await model.chooseSort(.relevance)
        XCTAssertEqual(model.activeSavedSearchID, first)
        model.beginSavingSearch()
        XCTAssertNil(model.savedSearches.edit, "already saved in this order")
    }

    /// A failed save shows a notice and stores nothing.
    func testAFailedSaveShowsANotice() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await search("invoice", in: model)
        model.beginSavingSearch()
        service.savedSearchStore.fail(with: RimuError.Storage(message: "disk full"))
        await model.commitSavedSearchEdit()
        XCTAssertNil(model.savedSearches.edit)
        XCTAssertEqual(model.notice?.hasPrefix("Could not save the search"), true)
        service.savedSearchStore.fail(with: nil)
        XCTAssertTrue(service.savedSearchStore.all.isEmpty)
    }

    // MARK: Opening

    /// A click on a saved search puts its query in the field and shows its
    /// results in its order, from a mailbox or from another search.
    func testOpeningASavedSearchRunsItInItsOrder() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await save("invoice", as: "Invoices", in: model)
        await model.chooseSort(.oldestFirst)
        await save("from:anna invoice", as: "Anna", in: model)
        let invoices: Int64 = model.savedSearches.items[0].id
        let anna: Int64 = model.savedSearches.items[1].id
        XCTAssertEqual(model.savedSearches.items.map(\.sort), [.relevance, .oldestFirst])

        await model.clearSearch()
        XCTAssertNil(model.activeSavedSearchID)
        XCTAssertEqual(model.searchSort, .relevance)

        await model.openSavedSearch(anna)
        XCTAssertEqual(model.searchText, "from:anna invoice")
        XCTAssertEqual(model.searchSort, .oldestFirst)
        XCTAssertEqual(model.list.source, .search(query: "from:anna invoice", sort: .oldestFirst))
        XCTAssertEqual(model.activeSavedSearchID, anna)
        XCTAssertNil(model.sidebar.selection, "no mailbox row is selected during a search")

        await model.openSavedSearch(invoices)
        XCTAssertEqual(model.list.source, .search(query: "invoice", sort: .relevance))
        XCTAssertEqual(model.list.rows.map(\.id), [5, 4, 2])
        XCTAssertEqual(model.activeSavedSearchID, invoices)

        await model.clearSearch()
        XCTAssertEqual(model.sidebar.selection, model.sidebar.defaultSelection, "Esc returns to the mailbox shown before")
    }

    // MARK: The menu

    /// A right-click opens Rename and Remove for that row without opening
    /// the search; the row carries the ring; Rename edits the name in place.
    func testTheMenuRenamesInPlace() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await save("invoice", as: "Invoices", in: model)
        await model.clearSearch()
        let id: Int64 = model.savedSearches.items[0].id

        model.openSavedSearchMenu(id, at: CGPoint(x: 80, y: 420))
        XCTAssertEqual(model.rowMenu?.target, .savedSearch(id))
        XCTAssertEqual(
            model.rowMenu?.entries, [.item(.renameSavedSearch, enabled: true), .item(.removeSavedSearch, enabled: true)])
        XCTAssertEqual(model.rowMenuRing, .savedSearch(id))
        XCTAssertFalse(model.list.isSearch, "a right-click does not run the search")

        await model.chooseRowMenu(.renameSavedSearch)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(model.savedSearches.edit, .rename(id: id))
        XCTAssertEqual(model.savedSearches.editText, "Invoices")
        model.savedSearches.editText = "Bills"
        await model.commitSavedSearchEdit()
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Bills"])

        model.renameSavedSearch(id)
        model.savedSearches.editText = ""
        await model.commitSavedSearchEdit()
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Bills"], "an empty name keeps the old one")

        model.renameSavedSearch(id)
        model.savedSearches.editText = "Other"
        model.cancelSavedSearchEdit()
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Bills"], "Esc keeps the old one")
    }

    /// Remove takes the row away and offers "Removed <name>"; undo puts it
    /// back in its place.
    func testRemoveOffersUndoAndUndoRestoresThePlace() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await save("invoice", as: "Invoices", in: model)
        await save("from:anna invoice", as: "Anna", in: model)
        let invoices: SavedSearchInfo = model.savedSearches.items[0]

        model.openSavedSearchMenu(invoices.id, at: CGPoint(x: 80, y: 420))
        await model.chooseRowMenu(.removeSavedSearch)
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Anna"])
        XCTAssertEqual(model.undo.offer?.label, "Removed Invoices")
        XCTAssertEqual(model.undo.offer?.kind, .savedSearchRemoved(invoices))
        XCTAssertTrue(model.list.isSearch, "the results on screen stay")

        await model.undoFromBar()
        XCTAssertEqual(model.savedSearches.items, [invoices, model.savedSearches.items[1]])
        XCTAssertEqual(model.savedSearches.items.map(\.name), ["Invoices", "Anna"])
    }

    /// Removing the saved search that is open brings "Save search" back.
    func testRemovingTheOpenSavedSearchOffersSavingAgain() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await save("invoice", as: "Invoices", in: model)
        let id: Int64 = model.savedSearches.items[0].id
        XCTAssertFalse(model.showsSaveSearch)
        await model.removeSavedSearch(id)
        XCTAssertNil(model.activeSavedSearchID)
        XCTAssertTrue(model.showsSaveSearch)
    }

    // MARK: The command

    /// Save Search is `⌘S` in every preset, in the Mailbox menu and the
    /// palette's actions, and does not run in a message window.
    func testTheCommandsPresentation() {
        XCTAssertEqual(MailCommand.saveSearch.title, "Save Search")
        XCTAssertEqual(MailCommand.saveSearch.group, .navigation)
        XCTAssertEqual(MailCommand.saveSearch.icon, .search)
        for preset in KeymapPreset.allCases {
            XCTAssertEqual(MailCommand.saveSearch.shortcutLabel(in: preset), "⌘S")
            XCTAssertEqual(
                MailCommand.saveSearch.menuShortcut(in: preset), KeyboardShortcut("s", modifiers: .command))
        }
        XCTAssertFalse(AppModel.runsInMessageWindow(.saveSearch))
        XCTAssertEqual(RowMenuItem.renameSavedSearch.title, "Rename")
        XCTAssertEqual(RowMenuItem.removeSavedSearch.title, "Remove")
        XCTAssertNil(RowMenuItem.renameSavedSearch.key)
        XCTAssertEqual(SavedSearchText.removed("Invoices"), "Removed Invoices")
    }

    /// Every order of the core has one of the app's, and back.
    func testEverySortOrderRoundTrips() {
        for sort in SearchResultsSort.allCases {
            XCTAssertEqual(SearchResultsSort(core: sort.core), sort)
        }
    }
}
