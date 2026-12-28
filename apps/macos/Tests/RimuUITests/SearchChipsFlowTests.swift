import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Filter chips, relevance groups and ⌘ Enter through the app model over the
/// fake service (spec items 1 to 15).
@MainActor
final class SearchChipsFlowTests: XCTestCase {
    /// A fake with two accounts, an inbox with messages 1...5, an archive and one known person.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addAccount(id: 2, email: "me@home.example")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages(Array(1...5), to: 10)
        service.setAddressBook([Person(name: "Anna Petrova", email: "anna@petrova.studio")])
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

    /// The chips' "operator:value" labels.
    ///
    /// - Parameter chips: The chips.
    /// - Returns: The labels.
    private func labels(_ chips: [FilterChip]) -> [String] {
        chips.map { $0.operatorLabel + $0.value }
    }

    // MARK: Groups

    /// Word matches come under "Best matches", meaning-only ones under
    /// "Similar in meaning". By date there are date headings, over the word
    /// matches only; the others are listed when there are none.
    func testRelevanceGroupsAndDateOrder() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [4, 2, 5])
        service.setSearchDetails("invoice", meaningOnly: [5])
        let model: AppModel = await makeModel(service)
        await search("invoice", in: model)
        XCTAssertEqual(model.list.rows.map(\.meaningOnly), [false, false, true])
        let groups: [MessageGroup] = MessageGroup.forList(model.list.rows, source: model.list.source, byDay: true)
        XCTAssertEqual(groups.map(\.title), ["Best matches", "Similar in meaning"])
        XCTAssertEqual(groups.map { $0.rows.map(\.id) }, [[4, 2], [5]])

        for sort in [SearchResultsSort.newestFirst, .oldestFirst] {
            await search("invoice", in: model)
            await model.chooseSort(sort)
            let dated: [MessageGroup] = MessageGroup.forList(model.list.rows, source: model.list.source, byDay: true)
            XCTAssertFalse(dated.contains { $0.title == "Best matches" || $0.title == "Similar in meaning" })
            XCTAssertEqual(dated.flatMap(\.rows).map(\.id), [4, 2], "\(sort)")

            service.setSearchHits("bill", [5])
            service.setSearchDetails("bill", meaningOnly: [5])
            await search("bill", in: model)
            await model.chooseSort(sort)
            XCTAssertEqual(model.list.rows.map(\.id), [5], "\(sort)")
        }
    }

    // MARK: Chips

    /// The bar's chips follow the text and the core's corrections; the right group hides typed operators.
    func testChipsFollowTheQuery() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("from:anna invoce", [1])
        service.setSearchDetails("from:anna invoce", corrections: [SearchCorrection(typed: "invoce", used: "invoice")])
        let model: AppModel = await makeModel(service)
        await search("from:anna invoce", in: model)
        XCTAssertEqual(labels(model.filterChips.query), ["from:anna", "invoce → invoice"])
        XCTAssertEqual(labels(model.filterChips.suggestions), ["has:attachment", "in:any folder", "account:all", "after:any time"])
    }

    /// The x of an operator removes it and searches again.
    func testRemoveOperatorReruns() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("from:anna invoice", [1])
        service.setSearchHits("invoice", [2, 3])
        let model: AppModel = await makeModel(service)
        await search("from:anna invoice", in: model)
        model.removeFilterChip(try XCTUnwrap(model.filterChips.query.first))
        await model.searchTask?.value
        XCTAssertEqual(model.searchText, "invoice")
        XCTAssertEqual(model.list.rows.map(\.id), [2, 3])
        XCTAssertEqual(service.searchOrderLog.last?.query, "invoice")
    }

    /// A correction's x searches the word as typed, quoted; its body puts the correction in.
    func testCorrectionChipActions() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoce", [1])
        service.setSearchDetails("invoce", corrections: [SearchCorrection(typed: "invoce", used: "invoice")])
        let model: AppModel = await makeModel(service)
        await search("invoce", in: model)

        model.removeFilterChip(try XCTUnwrap(model.filterChips.query.first))
        await model.searchTask?.value
        XCTAssertEqual(model.searchText, "\"invoce\"")
        XCTAssertEqual(service.searchOrderLog.last?.query, "\"invoce\"")
        XCTAssertTrue(model.filterChips.query.isEmpty, "no correction for a quoted word")

        await search("invoce", in: model)
        model.clickFilterChip(try XCTUnwrap(model.filterChips.query.first))
        await model.searchTask?.value
        XCTAssertEqual(model.searchText, "invoice")
        XCTAssertEqual(service.searchOrderLog.last?.query, "invoice")
    }

    /// Clicking a person chip selects its value and lists people for it.
    func testClickingAPersonChipSelectsItsValue() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("from:anna invoice", [1])
        let model: AppModel = await makeModel(service)
        await search("from:anna invoice", in: model)
        model.searchFocusChanged(false)
        model.clickFilterChip(try XCTUnwrap(model.filterChips.query.first))
        XCTAssertEqual(model.searchCaretRequest?.caret, 5)
        XCTAssertEqual(model.searchCaretRequest?.length, 4)
        model.searchCaretReader = { 5 }
        model.searchFocusChanged(true)
        model.searchCaretMoved(to: 5, length: 4)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(model.showsSearchHints)
        XCTAssertEqual(model.searchHints.list?.header, "PEOPLE")
        XCTAssertEqual(model.searchHints.list?.rows.first?.person?.email, "anna@petrova.studio")
    }

    /// Clicking a date chip selects its value and lists the dates; a free-text chip only selects its token.
    func testClickingDateAndTextChips() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await search("after:7d subject:plan", in: model)
        model.searchFocusChanged(true)
        model.clickFilterChip(model.filterChips.query[0])
        XCTAssertEqual(model.searchCaretRequest.map { [$0.caret, $0.length] }, [6, 2])
        XCTAssertEqual(model.searchHints.list?.header, "AFTER")

        model.clickFilterChip(model.filterChips.query[1])
        XCTAssertEqual(model.searchCaretRequest.map { [$0.caret, $0.length] }, [9, 12])
        XCTAssertFalse(model.showsSearchHints)
    }

    /// Grey chips: has: appends the filter and searches; in: appends the bare operator and opens the folders.
    func testGreyChips() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [1])
        service.setSearchHits("invoice has:attachment", [2])
        let model: AppModel = await makeModel(service)
        await search("invoice", in: model)
        model.clickFilterChip(try XCTUnwrap(model.filterChips.suggestions.first))
        await model.searchTask?.value
        XCTAssertEqual(model.searchText, "invoice has:attachment")
        XCTAssertEqual(model.list.rows.map(\.id), [2])
        XCTAssertEqual(labels(model.filterChips.suggestions), ["in:any folder", "account:all", "after:any time"])

        model.searchFocusChanged(true)
        model.clickFilterChip(model.filterChips.suggestions[0])
        XCTAssertEqual(model.searchText, "invoice has:attachment in:")
        XCTAssertEqual(model.searchCaretRequest.map { [$0.caret, $0.length] }, [26, 0])
        XCTAssertTrue(model.showsSearchHints)
        XCTAssertEqual(model.searchHints.list?.rows.map(\.id).prefix(3), ["all", "INBOX", "Archive"])
        XCTAssertEqual(labels(model.filterChips.suggestions), ["account:all", "after:any time"], "a bare operator hides its chip")
    }

    // MARK: ⌘ Enter

    /// ⌘ Enter opens the selected search result in a tab; without a search it is left alone.
    func testCommandEnterOpensTheResultInATab() async throws {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [4, 2])
        let model: AppModel = await makeModel(service)
        XCTAssertFalse(model.openSelectedResultInTab(), "no search")
        await search("invoice", in: model)
        await model.moveFromSearchToResults()
        XCTAssertTrue(model.openSelectedResultInTab())
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.tabs.tabs.count, 1)
        XCTAssertNotNil(model.tabs.active)
    }
}
