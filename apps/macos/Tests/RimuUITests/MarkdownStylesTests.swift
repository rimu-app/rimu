import XCTest

@testable import RimuUI

/// The styled runs of a Markdown draft (what the editor draws semibold,
/// italic, struck, monospaced or as a heading) and the new markers that go
/// with them.
final class MarkdownStylesTests: XCTestCase {
    /// The styled stretches of a text, as "text=style" strings.
    ///
    /// - Parameter text: The Markdown.
    /// - Returns: Each run's text and style letters (B, I, S, C, H, T), in order.
    private func runs(_ text: String) -> [String] {
        let source: NSString = text as NSString
        return MarkdownStyles.runs(in: text).map { "\(source.substring(with: $0.range))=\(Self.letters($0.style))" }
    }

    /// The marker substrings found in a text.
    ///
    /// - Parameter text: The Markdown.
    /// - Returns: The text of each marker range, in order.
    private func markers(_ text: String) -> [String] {
        let source: NSString = text as NSString
        return MarkdownMarkers.ranges(in: text).map { source.substring(with: $0) }
    }

    /// Letters for a style.
    ///
    /// - Parameter style: The style.
    /// - Returns: One letter per style it contains, in a fixed order.
    private static func letters(_ style: MarkdownTextStyle) -> String {
        var out: String = ""
        if style.contains(.heading) { out += "H" }
        if style.contains(.bold) { out += "B" }
        if style.contains(.italic) { out += "I" }
        if style.contains(.strikethrough) { out += "S" }
        if style.contains(.code) { out += "C" }
        if style.contains(.table) { out += "T" }
        return out
    }

    /// Bold, italic and both; the markers are not part of the run.
    func testEmphasis() {
        XCTAssertEqual(runs("a **bold** b"), ["bold=B"])
        XCTAssertEqual(runs("a *it* b"), ["it=I"])
        XCTAssertEqual(runs("a _it_ and __bold__"), ["it=I", "bold=B"])
        XCTAssertEqual(runs("***both***"), ["both=BI"])
        XCTAssertEqual(runs("**a *b* c**"), ["a *=B", "b=BI", "* c=B"])
        XCTAssertEqual(runs("2 * 3 = 6 and **unmatched"), [])
    }

    /// `~~text~~` is struck and its tildes are markers; other tilde runs are not.
    func testStrikethrough() {
        XCTAssertEqual(runs("a ~~gone~~ b"), ["gone=S"])
        XCTAssertEqual(markers("a ~~gone~~ b"), ["~~", "~~"])
        XCTAssertEqual(runs("~~**both**~~"), ["**=S", "both=BS", "**=S"])
        XCTAssertEqual(runs("~10 or ~~ alone or ~~~three~~~"), [])
        XCTAssertEqual(markers("~10 or ~~ alone"), [])
        XCTAssertEqual(runs("`~~code~~`"), ["~~code~~=C"])
    }

    /// Inline code is monospaced and never parsed further.
    func testInlineCode() {
        XCTAssertEqual(runs("add `PO-4471` here"), ["PO-4471=C"])
        XCTAssertEqual(runs("`**not bold**`"), ["**not bold**=C"])
        XCTAssertEqual(runs("``a ` b``"), ["a ` b=C"])
    }

    /// A fenced block is monospaced, delimiter lines included; an unclosed
    /// fence runs to the end.
    func testFencedCode() {
        XCTAssertEqual(runs("a\n```swift\nlet **x**\n```\nb"), ["```swift=C", "let **x**=C", "```=C"])
        XCTAssertEqual(runs("```\nopen\nstill"), ["```=C", "open=C", "still=C"])
        XCTAssertEqual(MarkdownStyles.styling(of: "```\na\n```\n````\nb").fenceDelimiters, [3, -3, 4])
        XCTAssertEqual(MarkdownStyles.styling(of: "no fences").fenceDelimiters, [])
    }

    /// A heading line is a heading from its hashes to its end; emphasis inside combines.
    func testHeading() {
        XCTAssertEqual(runs("## Hours\ntext"), ["## Hours=H"])
        XCTAssertEqual(runs("# A *b*"), ["# A *=H", "b=HI", "*=H"])
        XCTAssertEqual(runs("#hashtag\n####### seven"), [])
        XCTAssertEqual(runs("> ## Quoted"), ["## Quoted=H"])
    }

    /// A line starting with `|` is a table line; pipes are markers, and so
    /// are the dashes and colons of a separator row.
    func testTable() {
        let table: String = "| Week | Hours |\n| ---- | :---: |\n| 47   | 20.0  |"
        XCTAssertEqual(runs(table), ["| Week | Hours |=T", "| ---- | :---: |=T", "| 47   | 20.0  |=T"])
        XCTAssertEqual(markers(table), ["|", "|", "|", "|", "----", "|", ":---:", "|", "|", "|", "|"])
        XCTAssertEqual(markers("| a - b | c |"), ["|", "|", "|"], "dashes in a body row are text")
        XCTAssertEqual(markers("| a \\| b |"), ["|", "|"], "an escaped pipe is text")
        XCTAssertEqual(markers("a | b"), [], "a pipe inside a sentence is text")
        XCTAssertEqual(markers("| **x** |"), ["|", "**", "**", "|"])
        XCTAssertEqual(runs("```\n| a |\n```"), ["```=C", "| a |=C", "```=C"], "no tables inside a fence")
    }

    /// Runs are sorted, non-empty and never overlap; ranges are UTF-16.
    func testRunsAreSortedAndUTF16() {
        let text: String = "😀 **жир** и `код`\n## Заголовок 🎉\n| а | б |\n~~нет~~"
        let found: [MarkdownStyleRun] = MarkdownStyles.runs(in: text)
        var previousEnd: Int = 0
        for run in found {
            XCTAssertGreaterThan(run.range.length, 0)
            XCTAssertGreaterThanOrEqual(run.range.location, previousEnd)
            XCTAssertFalse(run.style.isEmpty)
            previousEnd = run.range.location + run.range.length
        }
        XCTAssertLessThanOrEqual(previousEnd, (text as NSString).length)
        XCTAssertEqual(runs(text), ["жир=B", "код=C", "## Заголовок 🎉=H", "| а | б |=T", "нет=S"])
        XCTAssertEqual(found.first?.range, NSRange(location: 5, length: 3), "the emoji is two UTF-16 units")
    }

    /// Markers stay sorted and non-overlapping with the new kinds in.
    func testMarkersStaySorted() {
        let text: String = "| ~~a~~ | `b` |\n| --- | --- |\n## T ~~x~~\n> - **b** ~~c~~"
        var previousEnd: Int = 0
        for range in MarkdownMarkers.ranges(in: text) {
            XCTAssertGreaterThanOrEqual(range.location, previousEnd)
            previousEnd = range.location + range.length
        }
    }

    /// An edit restyles its own paragraphs, or everything when fences changed
    /// or the edit is unknown.
    func testRestyleRange() {
        let text: String = "one\ntwo **b**\nthree\n"
        let whole: NSRange = NSRange(location: 0, length: (text as NSString).length)
        XCTAssertEqual(
            MarkdownStyles.restyleRange(in: text, edited: NSRange(location: 6, length: 1), fencesChanged: false),
            NSRange(location: 4, length: 10))
        XCTAssertEqual(
            MarkdownStyles.restyleRange(in: text, edited: NSRange(location: 2, length: 4), fencesChanged: false),
            NSRange(location: 0, length: 14), "an edit across a line break covers both paragraphs")
        XCTAssertEqual(MarkdownStyles.restyleRange(in: text, edited: NSRange(location: 6, length: 1), fencesChanged: true), whole)
        XCTAssertEqual(MarkdownStyles.restyleRange(in: text, edited: nil, fencesChanged: false), whole)
        XCTAssertEqual(
            MarkdownStyles.restyleRange(in: text, edited: NSRange(location: 99, length: 5), fencesChanged: false),
            NSRange(location: whole.length, length: 0), "an out-of-range edit is clamped")
    }

    /// A long draft is scanned quickly (the scan runs on every keystroke).
    func testPerformance() {
        let paragraph: String = "Some **bold** and *italic* text with `code` and ~~struck~~ words.\n## Heading\n| a | b |\n| - | - |\n"
        let text: String = String(repeating: paragraph, count: 2000)
        measure {
            _ = MarkdownStyles.styling(of: text)
        }
    }
}
