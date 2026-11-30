import XCTest

@testable import ShideUI

final class MarkdownMarkersTests: XCTestCase {
    /// The marker substrings found in a text.
    ///
    /// - Parameter text: The Markdown.
    /// - Returns: The text of each marker range, in order.
    private func markers(_ text: String) -> [String] {
        let ns: NSString = text as NSString
        return MarkdownMarkers.ranges(in: text).map { ns.substring(with: $0) }
    }

    /// Heading hashes plus the space are markers.
    func testHeading() {
        XCTAssertEqual(markers("# Title"), ["# "])
        XCTAssertEqual(markers("### Title"), ["### "])
        XCTAssertEqual(markers("#hashtag"), [])
        XCTAssertEqual(markers("####### seven"), [])
    }

    /// Emphasis pairs are markers.
    func testEmphasis() {
        XCTAssertEqual(markers("a **bold** b"), ["**", "**"])
        XCTAssertEqual(markers("a *it* b"), ["*", "*"])
        XCTAssertEqual(markers("a _it_ b"), ["_", "_"])
        XCTAssertEqual(markers("a __bold__ b"), ["__", "__"])
        XCTAssertEqual(markers("***both***"), ["***", "***"])
        XCTAssertEqual(markers("**a *b* c**"), ["**", "*", "*", "**"])
    }

    /// Lone or unpaired markers are not markers.
    func testNonMarkers() {
        XCTAssertEqual(markers("2 * 3 = 6"), [])
        XCTAssertEqual(markers("a lone * star"), [])
        XCTAssertEqual(markers("snake_case_word"), [])
        XCTAssertEqual(markers("**unmatched"), [])
        XCTAssertEqual(markers("a\\*b\\*"), [])
        XCTAssertEqual(markers("plain text"), [])
        XCTAssertEqual(markers(""), [])
    }

    /// Inline code delimiters are markers and its content is not parsed.
    func testInlineCode() {
        XCTAssertEqual(markers("a `code` b"), ["`", "`"])
        XCTAssertEqual(markers("a ``co`de`` b"), ["``", "``"])
        XCTAssertEqual(markers("`**not**`"), ["`", "`"])
        XCTAssertEqual(markers("a ` open"), [])
    }

    /// Fence lines mark their backticks; content inside is untouched.
    func testFences() {
        XCTAssertEqual(markers("```swift\n**x**\n# no\n> no\n```\n**y**"), ["```", "```", "**", "**"])
        XCTAssertEqual(markers("```\nunclosed **x**"), ["```"])
    }

    /// Quote and list markers include the following space.
    func testBlocks() {
        XCTAssertEqual(markers("> quote"), ["> "])
        XCTAssertEqual(markers("- item"), ["- "])
        XCTAssertEqual(markers("* item"), ["* "])
        XCTAssertEqual(markers("+ item"), ["+ "])
        XCTAssertEqual(markers("12. item"), ["12. "])
        XCTAssertEqual(markers("  - nested"), ["- "])
        XCTAssertEqual(MarkdownMarkers.ranges(in: "  - nested").first?.location, 2)
        XCTAssertEqual(markers("-nospace"), [])
        XCTAssertEqual(markers("> - item *x*"), ["> ", "- ", "*", "*"])
    }

    /// Links and images mark their brackets, parentheses and destination.
    func testLinksAndImages() {
        XCTAssertEqual(markers("[text](https://a.b/c_d_e)"), ["[", "](https://a.b/c_d_e)"])
        XCTAssertEqual(markers("![alt](cid:x@y)"), ["![", "](cid:x@y)"])
        XCTAssertEqual(markers("[no link] here"), [])
        XCTAssertEqual(markers("[**b**](u)"), ["[", "**", "**", "](u)"])
    }

    /// Offsets are UTF-16 (emoji take two units).
    func testUTF16Offsets() {
        let ranges: [NSRange] = MarkdownMarkers.ranges(in: "😀 **b**")
        XCTAssertEqual(ranges, [NSRange(location: 3, length: 2), NSRange(location: 6, length: 2)])
    }

    /// The Figma sample, segment by segment.
    func testFigmaSample() {
        let text: String = """
            # Heading
            Some **bold**, *italic* and `code`.
            > A quote
            - A list item
            1. A numbered item
            [A link](https://example.org)
            ![Hours by week](hours-w47.png)
            """
        XCTAssertEqual(
            markers(text),
            ["# ", "**", "**", "*", "*", "`", "`", "> ", "- ", "1. ", "[", "](https://example.org)", "![", "](hours-w47.png)"]
        )
    }

    /// Ranges are sorted and non-overlapping on a mixed text.
    func testSortedNonOverlapping() {
        let ranges: [NSRange] = MarkdownMarkers.ranges(in: "# a *b* [c](d)\n- **e** `f`\n```\nx\n```")
        for pair in zip(ranges, ranges.dropFirst()) {
            XCTAssertLessThanOrEqual(NSMaxRange(pair.0), pair.1.location)
        }
    }

    /// A 20k-character draft is scanned quickly.
    func testPerformance() {
        let text: String = String(repeating: "> quoted *line* with `code` and [l](u)\n", count: 520)
        measure { _ = MarkdownMarkers.ranges(in: text) }
    }
}
