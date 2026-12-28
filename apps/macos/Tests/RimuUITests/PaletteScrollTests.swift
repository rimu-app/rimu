import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// How the command palette's list scrolls: with the keys' highlight, not with the pointer's.
@MainActor
final class PaletteScrollTests: XCTestCase {
    /// The open palette in a window.
    ///
    /// - Returns: The palette and its list.
    /// - Throws: When the palette has no list.
    private func openPalette() async throws -> (PaletteModel, ListWindow) {
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero)
        await model.loadInitialState()
        model.openPalette()
        return (model.palette, try await ListWindow(CommandPaletteView(model: model), for: self))
    }

    /// A row the pointer reaches is highlighted where it is, even at the
    /// list's edge; the keys bring the next row into view.
    func testOnlyTheKeysScrollTheList() async throws {
        let (palette, list) = try await openPalette()
        await list.scroll(to: 200)

        for index in 0..<20 {
            palette.highlight(index)
            await list.settle()
            XCTAssertEqual(palette.highlighted, index)
            XCTAssertEqual(list.top, 200, "the pointer on row \(index) moved the list")
        }

        palette.move(by: 1)
        await list.settle()
        XCTAssertEqual(palette.highlighted, 20)
        XCTAssertGreaterThan(list.top, 200)

        palette.query = "a"
        await list.settle()
        XCTAssertEqual(list.top, 0, "a new query shows its best match")
    }

    /// The first row is highlighted and scrolled out of sight. What Return
    /// would run comes into view with the next key, also when that leaves the
    /// highlight on the first row.
    func testTheFirstRowComesBackIntoView() async throws {
        let (palette, list) = try await openPalette()
        for top in [200, 400, 600] as [CGFloat] {
            for query in ["a", "ar", "a", ""] {
                await list.scroll(to: top)
                palette.query = query
                await list.settle()
                XCTAssertEqual(palette.highlighted, 0)
                XCTAssertEqual(list.top, 0, "\"\(query)\" typed at \(top)")
            }
            await list.scroll(to: top)
            palette.move(by: -1)
            await list.settle()
            XCTAssertLessThan(list.top, 40, "Up at \(top)")
        }
    }

    /// The templates come into the open palette, whose list may be scrolled.
    func testNewEntriesStartAtTheTop() async throws {
        let (palette, list) = try await openPalette()
        await list.scroll(to: 400)
        palette.open(entries: palette.entries.reversed(), context: nil)
        await list.settle()
        XCTAssertEqual(list.top, 0)
    }

    /// A window made smaller keeps the highlighted row in sight, and nothing
    /// scrolls when only its width changes.
    func testASmallerWindow() async throws {
        let (palette, list) = try await openPalette()
        for _ in 0..<7 {
            palette.move(by: 1)
        }
        await list.settle()
        XCTAssertLessThan(list.top, 40)
        await list.resize(to: 330)
        XCTAssertGreaterThan(list.room, 20, "the footer is under it")
        XCTAssertGreaterThan(list.bottom, 26 + 8 * 34, "the eighth row")
        XCTAssertLessThan(list.top, 26 + 7 * 35)
        await list.scroll(to: 0)
        list.window.setContentSize(NSSize(width: 900, height: 330))
        await list.settle()
        XCTAssertEqual(list.top, 0)
    }

    /// The keys reach both ends of the list, whose rows are built only in sight.
    func testTheKeysReachBothEnds() async throws {
        let (palette, list) = try await openPalette()
        let last: Int = palette.results.count - 1

        for _ in 0..<last {
            palette.move(by: 1)
            await list.settle(turns: 2)
        }
        await list.settle()
        XCTAssertEqual(palette.highlighted, last)
        XCTAssertEqual(list.bottom, list.contentHeight, accuracy: 9, "the last row, less the padding under it")

        palette.move(by: -last)
        await list.settle()
        XCTAssertEqual(palette.highlighted, 0)
        XCTAssertLessThan(list.top, 40)
    }

    /// A header stands before the first result and wherever the section
    /// changes, and every line has an id of its own.
    func testLines() async throws {
        let (palette, _) = try await openPalette()
        let results: [PaletteEntry] = palette.results
        let lines: [PaletteLine] = PaletteLine.lines(of: results)

        XCTAssertEqual(Set(lines.map(\.id)).count, lines.count)
        var shown: [String] = []
        var section: PaletteSection?
        for line in lines {
            switch line {
            case .header(let next, _):
                XCTAssertNotEqual(next, section)
                section = next
            case .result(let entry, let index):
                XCTAssertEqual(entry.section, section)
                XCTAssertEqual(index, shown.count)
                shown.append(entry.id)
            }
        }
        XCTAssertEqual(shown, results.map(\.id))
        XCTAssertTrue(PaletteLine.lines(of: []).isEmpty)
    }

    /// The keys ask for the row to be shown and new results start over at the
    /// top; the pointer, and a removal that leaves the row where it was, move nothing.
    func testWhatRevealsARow() async throws {
        let (palette, _) = try await openPalette()
        var reveals: Int = palette.reveals

        palette.highlight(5)
        XCTAssertEqual(palette.reveals, reveals)

        palette.move(by: 1)
        reveals += 1
        XCTAssertEqual(palette.reveals, reveals)

        let first: String = palette.results[0].id
        palette.removeEntries { $0.id == first }
        reveals += 1
        XCTAssertEqual(palette.highlighted, 5, "the same entry, one place up")
        XCTAssertEqual(palette.reveals, reveals)

        let listings: Int = palette.listings
        palette.query = "a"
        XCTAssertEqual(palette.highlighted, 0)
        XCTAssertEqual(palette.listings, listings + 1)

        palette.move(by: -1)
        reveals += 1
        XCTAssertEqual(palette.reveals, reveals, "also on the first row already")

        let last: String = try XCTUnwrap(palette.results.last).id
        palette.removeEntries { $0.id == last }
        XCTAssertEqual(palette.reveals, reveals, "nothing changed for the highlighted row")
        XCTAssertEqual(palette.listings, listings + 1)

        let shown: String = palette.results[0].id
        palette.removeEntries { $0.id == shown }
        XCTAssertEqual(palette.highlighted, 0, "another entry in the first row")
        XCTAssertEqual(palette.listings, listings + 2)
        XCTAssertEqual(palette.reveals, reveals)
    }

    /// A row is drawn again when its entry, place or highlight changes, and only then.
    func testWhenARowIsDrawnAgain() async throws {
        let (palette, _) = try await openPalette()
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero)
        let row: PaletteResultRow = PaletteResultRow(model: model, entry: palette.results[1], index: 1, isSelected: false)

        XCTAssertEqual(row, PaletteResultRow(model: model, entry: palette.results[1], index: 1, isSelected: false))
        XCTAssertNotEqual(row, PaletteResultRow(model: model, entry: palette.results[1], index: 1, isSelected: true))
        XCTAssertNotEqual(row, PaletteResultRow(model: model, entry: palette.results[1], index: 2, isSelected: false))
        XCTAssertNotEqual(row, PaletteResultRow(model: model, entry: palette.results[2], index: 1, isSelected: false))
    }
}
