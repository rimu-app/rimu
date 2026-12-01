import AppKit
import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// The hint panel, Enter, Esc, Arrow Down and the Sort menu through the app
/// model over the fake service.
@MainActor
final class SearchHintsFlowTests: XCTestCase {
    /// A fake with one account, an inbox with messages 1...5, an archive and one known person.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages(Array(1...5), to: 10)
        service.setAddressBook([Person(name: "Anna Petrova", email: "anna@petrova.studio")])
        return service
    }

    /// A model over the fake, searching without debounce.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// Type text with the caret at its end, as the field does.
    private func type(_ text: String, into model: AppModel) {
        model.searchCaretReader = { text.utf16.count }
        model.updateSearch(text)
    }

    /// Focusing the empty field shows the operator list; Enter inserts "from:"
    /// with the caret after it; the panel then waits for a value.
    func testFocusShowsOperatorsAndEnterInserts() async {
        let model: AppModel = await makeModel(makeService())
        model.searchCaretReader = { 0 }
        model.searchFocusChanged(true)
        XCTAssertTrue(model.showsSearchHints)
        XCTAssertEqual(model.searchHints.list?.header, "FILTERS")

        XCTAssertTrue(model.handleSearchKey(.enter))
        XCTAssertEqual(model.searchText, "from:")
        XCTAssertEqual(model.searchCaretRequest?.caret, 5)
        XCTAssertFalse(model.showsSearchHints, "no person typed yet")
    }

    /// Typing a person's start lists the people the core suggests; Tab completes the address.
    func testPeopleCompletion() async throws {
        let model: AppModel = await makeModel(makeService())
        model.searchFocusChanged(true)
        type("from:an", into: model)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.searchHints.list?.header, "PEOPLE")
        XCTAssertTrue(model.handleSearchKey(.tab))
        XCTAssertEqual(model.searchText, "from:anna@petrova.studio ")
        XCTAssertEqual(model.searchCaretRequest?.caret, 25)
    }

    /// Enter on a highlighted person fills in the address and keeps the
    /// keyboard in the field; the next Enter runs the search.
    func testEnterCompletesThePersonThenSearches() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("from:anna@petrova.studio", [2])
        let model: AppModel = await makeModel(service)
        model.searchFocusChanged(true)
        type("from:an", into: model)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.searchHints.list?.header, "PEOPLE")

        XCTAssertTrue(model.handleSearchKey(.enter))
        XCTAssertEqual(model.searchText, "from:anna@petrova.studio ")
        XCTAssertEqual(model.searchCaretRequest?.caret, 25)
        XCTAssertTrue(model.searchFieldFocused)

        model.searchCaretReader = { 25 }
        model.searchCaretMoved(to: 25)
        XCTAssertFalse(model.showsSearchHints, "nothing to complete after the space")
        XCTAssertTrue(model.handleSearchKey(.enter))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(model.list.isSearch)
    }

    /// Esc closes the panel and keeps the text; the second Esc is left to the
    /// window (it clears the search as before). Typing reopens the panel.
    func testEscTwice() async {
        let model: AppModel = await makeModel(makeService())
        model.searchFocusChanged(true)
        type("is:", into: model)
        XCTAssertTrue(model.showsSearchHints)
        XCTAssertTrue(model.handleSearchKey(.escape))
        XCTAssertFalse(model.showsSearchHints)
        XCTAssertEqual(model.searchText, "is:")
        XCTAssertFalse(model.handleSearchKey(.escape))
        type("is:u", into: model)
        XCTAssertTrue(model.showsSearchHints)
    }

    /// With the panel open Up/Down move its selection; closed, Arrow Down is
    /// left to the window, which moves to the results.
    func testArrowDownWithAndWithoutPanel() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [4, 2])
        let model: AppModel = await makeModel(service)
        model.searchFocusChanged(true)
        type("", into: model)
        model.searchCaretReader = { 0 }
        model.searchFocusChanged(false)
        model.searchFocusChanged(true)
        XCTAssertTrue(model.handleSearchKey(.down))
        XCTAssertEqual(model.searchHints.selected, 1)

        type("invoice", into: model)
        await model.searchTask?.value
        XCTAssertFalse(model.showsSearchHints, "a plain word has no hints")
        XCTAssertFalse(model.handleSearchKey(.down))
        XCTAssertEqual(KeyCommandMonitor.leavesSearch(characters: KeyCommandMonitor.downArrow, modifiers: [], isTyping: true), true)
        await model.moveFromSearchToResults()
        XCTAssertEqual(model.list.selectedID, 4)
    }

    /// Enter runs the search for the text as typed at once, without the debounce.
    func testEnterRunsTheSearchNow() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [3])
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .seconds(3600)
        )
        await model.loadInitialState()
        type("invoice", into: model)
        XCTAssertFalse(model.list.isSearch)
        XCTAssertTrue(model.handleSearchKey(.enter))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(model.list.isSearch)
        XCTAssertEqual(model.list.rows.map(\.id), [3])
    }

    /// The search passes the chosen order and the time zone; choosing an order
    /// reloads the results; clearing the field goes back to relevance.
    func testSortReachesTheCoreAndResets() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [4, 2])
        let model: AppModel = await makeModel(service)
        type("invoice", into: model)
        await model.searchTask?.value
        let zone: Int32 = Int32(TimeZone.current.secondsFromGMT())
        XCTAssertEqual(service.searchOrderLog.last, FakeMailService.SearchOrder(query: "invoice", sort: .relevance, utcOffsetSeconds: zone))
        XCTAssertFalse(model.list.isInDateOrder, "results by relevance get no date headers")

        model.toggleSortMenu()
        XCTAssertEqual(model.sortMenu, SortMenuState(highlighted: .relevance))
        model.moveSortHighlight(by: 1)
        XCTAssertEqual(model.sortMenu?.highlighted, .newestFirst)
        await model.chooseSort(.oldestFirst)
        XCTAssertNil(model.sortMenu)
        XCTAssertEqual(model.searchSort, .oldestFirst)
        XCTAssertEqual(model.list.source, .search(query: "invoice", sort: .oldestFirst))
        XCTAssertEqual(service.searchOrderLog.last?.sort, .oldestFirst)
        XCTAssertTrue(model.list.isInDateOrder, "results by date keep their headers")

        type("invoice 2", into: model)
        await model.searchTask?.value
        XCTAssertEqual(service.searchOrderLog.last?.sort, .oldestFirst, "the order lasts while searching")

        await model.clearSearch()
        XCTAssertEqual(model.searchSort, .relevance)
        XCTAssertTrue(model.list.isInDateOrder, "a mailbox is in date order")
        type("invoice", into: model)
        await model.searchTask?.value
        XCTAssertEqual(service.searchOrderLog.last?.sort, .relevance)
    }

    /// The key monitor hands the panel plain Up, Down, Return, Tab and Esc while a field is edited.
    func testSearchPanelKeys() {
        XCTAssertEqual(KeyCommandMonitor.searchPanelKey(characters: "\u{F700}", modifiers: [.function, .numericPad], isTyping: true), .up)
        XCTAssertEqual(KeyCommandMonitor.searchPanelKey(characters: "\u{F701}", modifiers: [], isTyping: true), .down)
        XCTAssertEqual(KeyCommandMonitor.searchPanelKey(characters: "\r", modifiers: [], isTyping: true), .enter)
        XCTAssertEqual(KeyCommandMonitor.searchPanelKey(characters: "\t", modifiers: [], isTyping: true), .tab)
        XCTAssertEqual(KeyCommandMonitor.searchPanelKey(characters: "\u{1B}", modifiers: [], isTyping: true), .escape)
        XCTAssertNil(KeyCommandMonitor.searchPanelKey(characters: "\r", modifiers: [.command], isTyping: true))
        XCTAssertNil(KeyCommandMonitor.searchPanelKey(characters: "\u{F701}", modifiers: [], isTyping: false))
        XCTAssertNil(KeyCommandMonitor.searchPanelKey(characters: "a", modifiers: [], isTyping: true))
    }
}
