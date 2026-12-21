import AppKit
import RimuCore
import XCTest

@testable import RimuUI

/// Pasting HTML that holds a table into the Markdown editor: the core turns
/// it into Markdown, and the editor puts that on a paragraph of its own.
@MainActor
final class PastedTableTests: XCTestCase {
    /// The Markdown the stand-in conversion returns for HTML with a table.
    private static let table: String = "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n"
    /// HTML with a table, as a pasteboard offers it.
    private static let html: String = "<table><tr><td>a</td><td>b</td></tr><tr><td>1</td><td>2</td></tr></table>"

    // MARK: Where the block goes

    /// A block gets a blank line before and after, only where one is missing.
    func testABlockIsPutOnAParagraphOfItsOwn() {
        let block: String = "| t |\n"
        XCTAssertEqual(PastedBlock.text(block, in: "", selection: NSRange(location: 0, length: 0)), "| t |\n")
        XCTAssertEqual(PastedBlock.text(block, in: "Hi", selection: NSRange(location: 2, length: 0)), "\n\n| t |\n")
        XCTAssertEqual(PastedBlock.text(block, in: "Hi\n", selection: NSRange(location: 3, length: 0)), "\n| t |\n")
        XCTAssertEqual(PastedBlock.text(block, in: "Hi\n\n", selection: NSRange(location: 4, length: 0)), "| t |\n")
        XCTAssertEqual(
            PastedBlock.text(block, in: "Hi\n\nBye", selection: NSRange(location: 4, length: 0)), "| t |\n\n",
            "text right after the block is parted from it")
        XCTAssertEqual(
            PastedBlock.text(block, in: "Hi\n\n\nBye", selection: NSRange(location: 4, length: 0)), "| t |\n",
            "a line break that follows already makes the blank line")
        XCTAssertEqual(
            PastedBlock.text(block, in: "Hi there", selection: NSRange(location: 3, length: 5)), "\n\n| t |\n",
            "the selection is replaced")
        XCTAssertEqual(
            PastedBlock.text(block, in: "ab", selection: NSRange(location: 1, length: 0)), "\n\n| t |\n\n",
            "inside a line the text is parted on both sides")
    }

    // MARK: The editor

    /// HTML with a table is pasted as the Markdown the conversion gives, as
    /// one step to undo.
    func testHTMLWithATableIsPastedAsMarkdown() throws {
        let view: MarkdownEditor.MarkdownTextView = Self.editor(text: "Hi Anna,")
        var asked: [String] = []
        view.onPasteHTML = { html in
            asked.append(html)
            return Self.table
        }
        let board: NSPasteboard = Self.board(html: Self.html, text: "a\tb\n1\t2")
        defer { board.releaseGlobally() }
        let undo: UndoManager = try XCTUnwrap(view.undoManager)
        undo.removeAllActions()
        view.setSelectedRange(NSRange(location: 8, length: 0))

        XCTAssertTrue(view.pasteTables(from: board))
        XCTAssertEqual(asked, [Self.html])
        XCTAssertEqual(view.string, "Hi Anna,\n\n" + Self.table)
        XCTAssertEqual(view.selectedRange(), NSRange(location: (view.string as NSString).length, length: 0))
        undo.undo()
        XCTAssertEqual(view.string, "Hi Anna,", "one Undo takes the table back")
    }

    /// Without HTML, without a conversion, or when the conversion finds no
    /// table, nothing is pasted here: the plain paste takes over.
    func testOtherPastesAreLeftToThePlainPaste() {
        let view: MarkdownEditor.MarkdownTextView = Self.editor(text: "Hi")
        let withTable: NSPasteboard = Self.board(html: Self.html, text: "a b")
        let plain: NSPasteboard = Self.board(html: nil, text: "just text")
        defer {
            withTable.releaseGlobally()
            plain.releaseGlobally()
        }
        XCTAssertFalse(view.pasteTables(from: withTable), "an editor without the conversion")
        view.onPasteHTML = { _ in nil }
        XCTAssertFalse(view.pasteTables(from: withTable), "no table found")
        var asked: Int = 0
        view.onPasteHTML = { _ in
            asked += 1
            return Self.table
        }
        XCTAssertFalse(view.pasteTables(from: plain), "no HTML on the pasteboard")
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(view.string, "Hi")
    }

    /// HTML too large to read while the user waits is pasted as plain text.
    func testVeryLargeHTMLIsNotConverted() {
        let view: MarkdownEditor.MarkdownTextView = Self.editor(text: "")
        var asked: Int = 0
        view.onPasteHTML = { _ in
            asked += 1
            return Self.table
        }
        let large: String = Self.html + String(repeating: " ", count: MarkdownEditor.MarkdownTextView.pastedHTMLLimit)
        let board: NSPasteboard = Self.board(html: large, text: "a b")
        defer { board.releaseGlobally() }
        XCTAssertFalse(view.pasteTables(from: board))
        XCTAssertEqual(asked, 0)
    }

    /// Paste (`Cmd+V`) converts a table on the general pasteboard.
    func testPasteConvertsATableOnTheGeneralPasteboard() {
        let view: MarkdownEditor.MarkdownTextView = Self.editor(text: "")
        view.onPasteHTML = { _ in Self.table }
        let board: NSPasteboard = NSPasteboard.general
        let saved: [NSPasteboardItem] = Self.copyItems(of: board)
        defer {
            board.clearContents()
            board.writeObjects(saved)
        }
        board.clearContents()
        board.setString(Self.html, forType: .html)
        board.setString("a\tb\n1\t2", forType: .string)
        view.paste(nil)
        XCTAssertEqual(view.string, Self.table)
    }

    // MARK: The model

    /// The compose model hands pasted HTML to the core and returns its answer.
    func testTheComposeModelAsksTheCore() {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", signature: "")
        let accounts: [AccountInfo] = (try? service.accounts()) ?? []
        let model: ComposeModel = ComposeModel(
            draft: ComposeDraft.new(from: accounts[0]), accounts: accounts, initialFocus: .body, service: service)
        XCTAssertEqual(model.pastedTablesMarkdown(html: Self.html), FakeMailService.pastedTable)
        XCTAssertNil(model.pastedTablesMarkdown(html: "<p>text</p>"))
    }

    // MARK: Helpers

    /// An editor's text view in a window off screen, with undo.
    ///
    /// - Parameter text: Its text.
    /// - Returns: The view.
    private static func editor(text: String) -> MarkdownEditor.MarkdownTextView {
        let view: MarkdownEditor.MarkdownTextView = MarkdownEditor.MarkdownTextView(
            frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.string = text
        return view
    }

    /// A pasteboard of its own for one test.
    ///
    /// - Parameters:
    ///   - html: The HTML it offers, if any.
    ///   - text: The plain text it offers.
    /// - Returns: The pasteboard; release it when done.
    private static func board(html: String?, text: String) -> NSPasteboard {
        let board: NSPasteboard = NSPasteboard(name: NSPasteboard.Name("rimu-test-\(UUID().uuidString)"))
        board.clearContents()
        if let html {
            board.setString(html, forType: .html)
        }
        board.setString(text, forType: .string)
        return board
    }

    /// Copies of a pasteboard's items, to put back after a test.
    ///
    /// - Parameter board: The pasteboard.
    /// - Returns: The copies.
    private static func copyItems(of board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy: NSPasteboardItem = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }
}
