import Foundation
import KitteCore
import SwiftUI
import XCTest

@testable import KitteUI

/// Matched words shown highlighted while search results are browsed (Figma
/// "02 · Search results", light 10:352, dark 22:3010): in the rows, and in
/// the conversation opened from them.
@MainActor
final class SearchHighlightTests: XCTestCase {
    /// Build a model over a fake with five inbox messages and no debounce.
    ///
    /// - Returns: The fake and the model with the initial state loaded.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages(Array(1...5), to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// The highlighted pieces of a text.
    ///
    /// - Parameter parts: The pieces.
    /// - Returns: The matched ones' text.
    private func matched(_ parts: [SnippetPart]) -> [String] {
        parts.filter(\.highlighted).map(\.text)
    }

    /// The core cuts a text by the place's words; a word is matched whole
    /// whatever its case, and other places' words do not count.
    func testPartsUseThePlacesWords() {
        let highlight: SearchHighlight = SearchHighlight(
            subject: ["invoice", "invoices"], sender: ["anna"], body: [], attachmentNames: ["annual report"])
        let subject: [SnippetPart] = MatchText.parts("Re: Invoices from Anna", highlight: highlight, place: .subject)
        XCTAssertEqual(matched(subject), ["Invoices"])
        XCTAssertEqual(subject.map(\.text).joined(), "Re: Invoices from Anna")
        XCTAssertEqual(matched(MatchText.parts("Anna Lee", highlight: highlight, place: .sender)), ["Anna"])
        XCTAssertEqual(matched(MatchText.parts("Annual Report.pdf", highlight: highlight, place: .attachmentName)), ["Annual Report"])
        let plain: [SnippetPart] = [SnippetPart(text: "Invoices", highlighted: false)]
        XCTAssertEqual(MatchText.parts("Invoices", highlight: highlight, place: .body), plain)
        XCTAssertEqual(MatchText.parts("Invoices", highlight: nil, place: .subject), plain)
        for place in HighlightPlace.allCases {
            _ = highlight.terms(for: place)
        }
    }

    /// Matched pieces are text/accent; the rest carries no colour of its own.
    func testMatchedPiecesAreAccent() {
        let parts: [SnippetPart] = [SnippetPart(text: "the ", highlighted: false), SnippetPart(text: "invoice", highlighted: true)]
        let text: AttributedString = MatchText.attributed(parts, font: Typography.body)
        XCTAssertEqual(String(text.characters), "the invoice")
        let runs: [(String, Bool)] = text.runs.map { run in
            (String(text[run.range].characters), run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] != nil)
        }
        XCTAssertEqual(runs.map(\.0), ["the ", "invoice"])
        XCTAssertEqual(runs.map(\.1), [false, true])
    }

    /// The match background reaches the rendered mail as a custom property.
    func testThemeStyleCarriesTheMatchBackground() {
        let style: String = ThemeStyle.style(for: BuiltInThemes.arctic, onPaper: false)
        XCTAssertTrue(style.contains("--kitte-highlight-match:#c5ecdd;"), style)
        XCTAssertTrue(style.contains("--kitte-highlight-match:#1e4a42;"), style)
        let paper: String = ThemeStyle.style(for: BuiltInThemes.arctic, onPaper: true)
        XCTAssertFalse(paper.contains("#1e4a42"), "the paper card uses the light value in both schemes")
    }

    /// A search keeps its words; a hit opens with them marked in the body; a
    /// hit found by meaning alone opens plain; clearing the search drops them.
    func testOpenedHitIsRenderedWithTheSearchWords() async {
        let (service, model) = await makeApp()
        service.setSearchHits("Invoice in:all", [3, 4])
        service.setSearchDetails("Invoice in:all", meaningOnly: [4])
        model.updateSearch("Invoice in:all")
        await model.searchTask?.value
        XCTAssertEqual(model.list.searchHighlight?.body, ["invoice"])

        await model.show(3, markRead: false)
        XCTAssertEqual(model.reader.highlight?.subject, ["invoice"])
        XCTAssertEqual(service.highlightedRenders.map(\.id), [3])
        XCTAssertEqual(service.highlightedRenders.first?.terms, ["invoice"])

        await model.show(4, markRead: false)
        XCTAssertNil(model.reader.highlight, "found by meaning alone: nothing matched")
        XCTAssertEqual(service.highlightedRenders.map(\.id), [3])

        await model.clearSearch()
        XCTAssertNil(model.list.searchHighlight)
        XCTAssertNil(model.reader.highlight)
    }

    /// A tab opened from a result keeps the highlight while the search lasts
    /// and is rendered again without it once the search is cleared.
    func testTabDropsTheHighlightWhenTheSearchEnds() async throws {
        let (service, model) = await makeApp()
        service.setSearchHits("invoice", [3])
        model.updateSearch("invoice")
        await model.searchTask?.value

        await model.openInNewTab(3)
        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(tab.reader.highlight?.body, ["invoice"])
        XCTAssertEqual(service.highlightedRenders.map(\.id), [3])
        let plainBefore: Int = service.renderRequests.count

        await model.clearSearch()

        XCTAssertNil(tab.reader.highlight)
        XCTAssertEqual(service.highlightedRenders.count, 1, "rendered again without the words")
        XCTAssertEqual(service.renderRequests.count, plainBefore + 1)
        guard case .loaded = tab.reader.state.messages.first(where: { $0.id == 3 })?.body else {
            return XCTFail("the body is shown again")
        }
    }

    /// Outside a search nothing is highlighted.
    func testMailboxRowsOpenWithoutHighlight() async {
        let (service, model) = await makeApp()
        await model.show(2, markRead: false)
        XCTAssertNil(model.list.searchHighlight)
        XCTAssertNil(model.reader.highlight)
        XCTAssertTrue(service.highlightedRenders.isEmpty)
    }
}
