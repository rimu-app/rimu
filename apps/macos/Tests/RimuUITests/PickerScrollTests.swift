import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The lists under a text field show the row Return takes, however they were
/// scrolled: the Move picker, the recipient suggestions and the search hints.
@MainActor
final class PickerScrollTests: XCTestCase {
    /// The app model with forty folders.
    ///
    /// - Returns: The model, with its mail loaded.
    private func makeModel() async -> AppModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for index in 0..<40 {
            service.addMailbox(id: Int64(100 + index), accountID: 1, name: "Harbour \(index)", kind: .folder)
        }
        service.addMessages([1], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero)
        await model.loadInitialState()
        return model
    }

    /// The Move picker: typing and the arrows show the highlighted folder, the pointer leaves the list where it is.
    func testMovePicker() async throws {
        let model: AppModel = await makeModel()
        await model.selectMailbox(10)
        model.openMovePicker(for: [try XCTUnwrap(model.list.rows.first)])
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        let list: ListWindow = try ListWindow(MovePickerView(model: model, picker: picker), for: self)

        for query in ["h", "ha", ""] {
            list.scroll(to: 400)
            picker.query = query
            list.settle()
            XCTAssertEqual(picker.highlighted, 0)
            XCTAssertLessThan(list.top, 40, "\"\(query)\"")
        }
        list.scroll(to: 400)
        picker.move(by: -1)
        list.settle()
        XCTAssertLessThan(list.top, 40, "Up")

        list.scroll(to: 200)
        for index in 0..<20 {
            picker.highlight(index)
            list.settle(turns: 3)
            XCTAssertEqual(list.top, 200, "the pointer on row \(index) moved the list")
        }
        picker.move(by: 1)
        list.settle()
        XCTAssertGreaterThan(list.top, 200)
    }

    /// The recipient suggestions, cut to two rows.
    func testRecipientSuggestions() async throws {
        let service: FakeMailService = FakeMailService()
        service.setAddressBook((1...6).map { Person(name: "Sam \($0)", email: "sam\($0)@example.org") })
        let suggester: RecipientSuggester = RecipientSuggester(service: service, debounce: .zero)
        suggester.update(field: .to, token: "sa", exclude: [])
        await suggester.task?.value
        let height: CGFloat = RecipientSuggestionsView.height(rows: 2)
        let list: ListWindow = try ListWindow(
            RecipientSuggestionsView(suggester: suggester, height: height, onPick: { _ in }),
            size: CGSize(width: 320, height: height), for: self)

        list.scroll(to: 100)
        XCTAssertEqual(list.top, 100)
        suggester.update(field: .to, token: "sam", exclude: ["sam6@example.org"])
        await suggester.task?.value
        list.settle()
        XCTAssertEqual(suggester.selected?.email, "sam1@example.org")
        XCTAssertLessThan(list.top, 1)

        // The same people again; also before their answer is there, when Return takes the person too.
        list.scroll(to: 100)
        suggester.update(field: .to, token: "sam1", exclude: ["sam6@example.org"])
        list.settle(turns: 1)
        XCTAssertLessThan(list.top, 1, "while the answer is awaited")
        await suggester.task?.value
        for token in ["sa", "sam"] {
            suggester.update(field: .to, token: token, exclude: [])
            await suggester.task?.value
            list.settle()
        }
        list.scroll(to: 100)
        suggester.update(field: .to, token: "sa", exclude: [])
        await suggester.task?.value
        list.settle()
        XCTAssertEqual(suggester.selected?.email, "sam1@example.org")
        XCTAssertLessThan(list.top, 1, "the same people")

        list.scroll(to: 0)
        suggester.highlight(5)
        list.settle()
        XCTAssertEqual(list.top, 0, "the pointer does not scroll")
        suggester.move(by: -1)
        list.settle()
        XCTAssertGreaterThan(list.top, 50)
    }

    /// The search hints in a low window.
    func testSearchHints() async throws {
        let model: AppModel = await makeModel()
        let rows: [SearchHintRow] = SearchHints.operatorRows
        model.searchHints.show(SearchHintList(header: nil, rows: rows, mode: .operators))
        let list: ListWindow = try ListWindow(Hints(model: model), size: CGSize(width: 400, height: 100), for: self)

        list.scroll(to: 150)
        XCTAssertEqual(list.top, 150)
        model.searchHints.show(SearchHintList(header: nil, rows: Array(rows.dropFirst()), mode: .operators))
        list.settle()
        XCTAssertEqual(model.searchHints.selected, 0)
        XCTAssertLessThan(list.top, 1)

        list.scroll(to: 150)
        XCTAssertEqual(model.searchHints.handle(.up), .handled)
        list.settle()
        XCTAssertLessThan(list.top, 1, "Up on the first row")

        list.scroll(to: 150)
        model.searchHints.update(model.searchHints.list, textChanged: false)
        list.settle()
        XCTAssertEqual(list.top, 150, "the caret moved, nothing was typed")
        model.searchHints.update(model.searchHints.list, textChanged: true)
        list.settle()
        XCTAssertLessThan(list.top, 1, "more typed, the same rows")

        for _ in rows {
            XCTAssertEqual(model.searchHints.handle(.down), .handled)
        }
        list.settle()
        let end: CGFloat = list.top
        XCTAssertGreaterThan(end, 150)
        list.scroll(to: 0)
        XCTAssertEqual(model.searchHints.handle(.down), .handled)
        list.settle()
        XCTAssertEqual(list.top, end, accuracy: 1, "Down on the last row")
    }

    /// The rows of the panel's list.
    private struct Hints: View {
        /// The model.
        let model: AppModel

        /// The rows, cut to the window.
        var body: some View {
            SearchHintRowsView(model: model, rows: model.searchHints.list?.rows ?? [], maxHeight: 100)
        }
    }
}
