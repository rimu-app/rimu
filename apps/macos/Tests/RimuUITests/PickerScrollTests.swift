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
        let list: ListWindow = try await ListWindow(MovePickerView(model: model, picker: picker), for: self)

        for query in ["h", "ha", ""] {
            await list.scroll(to: 400)
            picker.query = query
            await list.settle()
            XCTAssertEqual(picker.highlighted, 0)
            XCTAssertLessThan(list.top, 40, "\"\(query)\"")
        }
        await list.scroll(to: 400)
        picker.move(by: -1)
        await list.settle()
        XCTAssertLessThan(list.top, 40, "Up")

        await list.scroll(to: 200)
        for index in 0..<20 {
            picker.highlight(index)
            await list.settle(turns: 3)
            XCTAssertEqual(list.top, 200, "the pointer on row \(index) moved the list")
        }
        picker.move(by: 1)
        await list.settle()
        XCTAssertGreaterThan(list.top, 200)
    }

    /// The Move picker's list is as high as its rows, 320 at most, and ends
    /// inside a small window, with the highlighted folder in sight.
    func testMovePickerInASmallWindow() async throws {
        let model: AppModel = await makeModel()
        await model.selectMailbox(10)
        model.openMovePicker(for: [try XCTUnwrap(model.list.rows.first)])
        let picker: MovePickerModel = try XCTUnwrap(model.movePicker)
        let list: ListWindow = try await ListWindow(MovePickerView(model: model, picker: picker), for: self)
        XCTAssertEqual(list.bottom - list.top, Metrics.scaled(320))

        picker.query = "Harbour 17"
        await list.settle()
        XCTAssertEqual(picker.results.count, 1)
        XCTAssertLessThan(list.contentHeight, 120)
        XCTAssertEqual(list.bottom - list.top, list.contentHeight)

        picker.query = ""
        picker.move(by: 8)
        await list.settle()
        await list.resize(to: 400)
        XCTAssertGreaterThan(list.room, 20, "the footer is under it")
        let row: CGFloat = (list.contentHeight - 40) / CGFloat(picker.results.count)
        XCTAssertGreaterThan(list.top, 0)
        XCTAssertGreaterThan(list.bottom, 9 * row)
    }

    /// The recipient suggestions, cut to two rows.
    func testRecipientSuggestions() async throws {
        let service: FakeMailService = FakeMailService()
        service.setAddressBook((1...6).map { Person(name: "Sam \($0)", email: "sam\($0)@example.org") })
        let suggester: RecipientSuggester = RecipientSuggester(service: service, debounce: .zero)
        suggester.update(field: .to, token: "sa", exclude: [])
        await suggester.task?.value
        let height: CGFloat = RecipientSuggestionsView.height(rows: 2)
        let list: ListWindow = try await ListWindow(
            RecipientSuggestionsView(suggester: suggester, height: height, onPick: { _ in }),
            size: CGSize(width: 320, height: height), for: self)

        await list.scroll(to: 100)
        XCTAssertEqual(list.top, 100)
        suggester.update(field: .to, token: "sam", exclude: ["sam6@example.org"])
        await suggester.task?.value
        await list.settle()
        XCTAssertEqual(suggester.selected?.email, "sam1@example.org")
        XCTAssertLessThan(list.top, 1)

        // The same people again; also before their answer is there, when Return takes the person too.
        await list.scroll(to: 100)
        suggester.update(field: .to, token: "sam1", exclude: ["sam6@example.org"])
        await list.settle(turns: 1)
        XCTAssertLessThan(list.top, 1, "while the answer is awaited")
        await suggester.task?.value
        for token in ["sa", "sam"] {
            suggester.update(field: .to, token: token, exclude: [])
            await suggester.task?.value
            await list.settle()
        }
        await list.scroll(to: 100)
        suggester.update(field: .to, token: "sa", exclude: [])
        await suggester.task?.value
        await list.settle()
        XCTAssertEqual(suggester.selected?.email, "sam1@example.org")
        XCTAssertLessThan(list.top, 1, "the same people")

        await list.scroll(to: 0)
        suggester.highlight(5)
        await list.settle()
        XCTAssertEqual(list.top, 0, "the pointer does not scroll")
        suggester.move(by: -1)
        await list.settle()
        XCTAssertGreaterThan(list.top, 50)
    }

    /// A list that gets shorter keeps the chosen row whole, and one that
    /// keeps its height stays where it was scrolled to: the recipients.
    func testAShorterRecipientList() async throws {
        let service: FakeMailService = FakeMailService()
        service.setAddressBook((1...6).map { Person(name: "Sam \($0)", email: "sam\($0)@example.org") })
        let suggester: RecipientSuggester = RecipientSuggester(service: service, debounce: .zero)
        suggester.update(field: .to, token: "sa", exclude: [])
        await suggester.task?.value
        let room: Room = Room(228)
        for index in [5, 3, 0] {
            suggester.highlight(index)
            for (before, after) in [(228, 168), (200, 168), (200, 90)] as [(CGFloat, CGFloat)] {
                room.height = before
                let list: ListWindow = try await ListWindow(
                    Resized(room: room) { RecipientSuggestionsView(suggester: suggester, height: $0, onPick: { _ in }) },
                    size: CGSize(width: 320, height: 300), for: self, scrolls: before < 228)
                room.height = after
                await list.settle()
                let name: String = "row \(index), \(before) to \(after)"
                XCTAssertLessThanOrEqual(list.top, CGFloat(index) * 36 + 0.5, name)
                XCTAssertGreaterThanOrEqual(list.bottom, CGFloat(index + 1) * 36 - 0.5, name)
                let away: CGFloat = index == 5 ? 0 : 20
                await list.scroll(to: away)
                room.width += 1
                await list.settle()
                XCTAssertEqual(list.top, away, name)
            }
        }
    }

    /// The same for the search hints.
    func testAShorterHintList() async throws {
        let model: AppModel = await makeModel()
        let rows: [SearchHintRow] = SearchHints.operatorRows
        let last: Int = rows.count - 1
        let room: Room = Room(600)
        for index in [last, 9, 0] {
            model.searchHints.show(SearchHintList(header: nil, rows: rows, mode: .operators))
            model.searchHints.select(index)
            for (before, after) in [(600, 435), (500, 435), (500, 100)] as [(CGFloat, CGFloat)] {
                room.height = before
                let list: ListWindow = try await ListWindow(
                    Resized(room: room) { SearchHintRowsView(model: model, rows: rows, maxHeight: $0) },
                    size: CGSize(width: 400, height: 700), for: self, scrolls: before < 576)
                room.height = after
                await list.settle()
                let name: String = "row \(index), \(before) to \(after)"
                XCTAssertLessThanOrEqual(list.top, CGFloat(index) * 32 + 0.5, name)
                XCTAssertGreaterThanOrEqual(list.bottom, CGFloat(index + 1) * 32 - 0.5, name)
                let away: CGFloat = index == last ? 0 : 60
                await list.scroll(to: away)
                room.width += 1
                await list.settle()
                XCTAssertEqual(list.top, away, name)
            }
        }
    }

    /// The room a list has.
    @MainActor
    @Observable
    final class Room {
        /// The height.
        var height: CGFloat
        /// The width around it.
        var width: CGFloat = 400

        /// Room of a height.
        ///
        /// - Parameter height: The height.
        init(_ height: CGFloat) {
            self.height = height
        }
    }

    /// A list in room that changes.
    private struct Resized<List: View>: View {
        /// The room.
        let room: Room
        /// The list for a height.
        let list: (CGFloat) -> List

        /// The list at the top of the room.
        var body: some View {
            list(room.height).frame(width: room.width).frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// The search hints in a low window.
    func testSearchHints() async throws {
        let model: AppModel = await makeModel()
        let rows: [SearchHintRow] = SearchHints.operatorRows
        model.searchHints.show(SearchHintList(header: nil, rows: rows, mode: .operators))
        let list: ListWindow = try await ListWindow(Hints(model: model), size: CGSize(width: 400, height: 100), for: self)

        await list.scroll(to: 150)
        XCTAssertEqual(list.top, 150)
        model.searchHints.show(SearchHintList(header: nil, rows: Array(rows.dropFirst()), mode: .operators))
        await list.settle()
        XCTAssertEqual(model.searchHints.selected, 0)
        XCTAssertLessThan(list.top, 1)

        await list.scroll(to: 150)
        XCTAssertEqual(model.searchHints.handle(.up), .handled)
        await list.settle()
        XCTAssertLessThan(list.top, 1, "Up on the first row")

        await list.scroll(to: 150)
        model.searchHints.update(model.searchHints.list, textChanged: false)
        await list.settle()
        XCTAssertEqual(list.top, 150, "the caret moved, nothing was typed")
        model.searchHints.update(model.searchHints.list, textChanged: true)
        await list.settle()
        XCTAssertLessThan(list.top, 1, "more typed, the same rows")

        for _ in rows {
            XCTAssertEqual(model.searchHints.handle(.down), .handled)
        }
        await list.settle()
        let end: CGFloat = list.top
        XCTAssertGreaterThan(end, 150)
        await list.scroll(to: 0)
        XCTAssertEqual(model.searchHints.handle(.down), .handled)
        await list.settle()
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
