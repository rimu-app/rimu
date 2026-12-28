import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// How the command palette's list scrolls: with the keys' highlight, not with the pointer's.
@MainActor
final class PaletteScrollTests: XCTestCase {
    /// A window far outside every display with the open palette in it.
    ///
    /// - Returns: The palette and its list's scroll view.
    /// - Throws: When the list has no scroll view.
    private func openPalette() async throws -> (PaletteModel, NSScrollView) {
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero)
        await model.loadInitialState()
        model.openPalette()
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 800, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host: NSView = NSHostingView(rootView: CommandPaletteView(model: model).frame(width: 800, height: 600))
        window.contentView = host
        addTeardownBlock { @MainActor in window.close() }
        window.orderFrontRegardless()
        settle(window)
        return (model.palette, try XCTUnwrap(scrollView(in: host)))
    }

    /// Let SwiftUI take in a change and lay the window out.
    ///
    /// - Parameters:
    ///   - window: The window.
    ///   - turns: How many turns of the run loop.
    private func settle(_ window: NSWindow, turns: Int = 10) {
        for _ in 0..<turns {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            window.layoutIfNeeded()
        }
    }

    /// The first scroll view under a view.
    ///
    /// - Parameter view: The root.
    /// - Returns: The scroll view, if any.
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView {
            return found
        }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    /// A row the pointer reaches is highlighted where it is, even at the
    /// list's edge; the keys bring the next row into view.
    func testOnlyTheKeysScrollTheList() async throws {
        let (palette, list) = try await openPalette()
        let window: NSWindow = try XCTUnwrap(list.window)
        list.contentView.scroll(to: NSPoint(x: 0, y: 200))
        settle(window)

        for index in 0..<20 {
            palette.highlight(index)
            settle(window)
            XCTAssertEqual(palette.highlighted, index)
            XCTAssertEqual(list.contentView.bounds.minY, 200, "the pointer on row \(index) moved the list")
        }

        palette.move(by: 1)
        settle(window)
        XCTAssertEqual(palette.highlighted, 20)
        XCTAssertGreaterThan(list.contentView.bounds.minY, 200)

        palette.query = "a"
        settle(window)
        XCTAssertLessThan(list.contentView.bounds.minY, 30, "a new query shows its best match")
    }

    /// The keys reach both ends of the list, whose rows are built only in sight.
    func testTheKeysReachBothEnds() async throws {
        let (palette, list) = try await openPalette()
        let window: NSWindow = try XCTUnwrap(list.window)
        let last: Int = palette.results.count - 1

        for _ in 0..<last {
            palette.move(by: 1)
            settle(window, turns: 2)
        }
        settle(window)
        XCTAssertEqual(palette.highlighted, last)
        let content: NSView = try XCTUnwrap(list.documentView)
        XCTAssertEqual(list.contentView.bounds.maxY, content.frame.height, accuracy: 9, "the last row, less the padding under it")

        palette.move(by: -last)
        settle(window)
        XCTAssertEqual(palette.highlighted, 0)
        XCTAssertLessThan(list.contentView.bounds.minY, 40)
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

    /// Every way the highlight moves asks for the row to be shown, except the
    /// pointer; staying on a row asks for nothing.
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

        palette.query = "a"
        reveals += 1
        XCTAssertEqual(palette.highlighted, 0)
        XCTAssertEqual(palette.reveals, reveals)

        palette.move(by: -1)
        XCTAssertEqual(palette.reveals, reveals, "already on the first row")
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
