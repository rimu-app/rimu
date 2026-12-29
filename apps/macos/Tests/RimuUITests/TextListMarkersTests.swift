import XCTest

@testable import RimuUI

/// The starts of a rich text list's lines become Markdown markers.
final class TextListMarkersTests: XCTestCase {
    /// Write the lines of one list as Markdown.
    ///
    /// - Parameter lines: Each line and the lists it is in, `true` for a numbered one.
    /// - Returns: The lines with Markdown markers; one without a marker as it was.
    private func markdown(_ lines: [(String, [Bool])]) -> [String] {
        var markers: TextListMarkers = TextListMarkers()
        return lines.map { line, levels in
            guard let start = markers.next(line, levels: levels) else {
                return line
            }
            return start.markdown + (line as NSString).substring(from: start.length)
        }
    }

    /// Numbers keep their value, bullets become dashes.
    func testNumbersAndBullets() {
        XCTAssertEqual(markdown([("\t1.\tOne", [true]), ("\t2)\tTwo", [true])]), ["1. One", "2. Two"])
        XCTAssertEqual(markdown([("\t•\tOne", [false]), ("\t⁃\tTwo", [false])]), ["- One", "- Two"])
    }

    /// An inner line is indented to the text of the line it belongs to.
    func testInnerListsAreIndented() {
        XCTAssertEqual(
            markdown([
                ("\t10.\tTen", [true]), ("\t◦\tInner", [true, false]), ("\t1.\tInnermost", [true, false, true]),
                ("\t11.\tEleven", [true]),
            ]),
            ["10. Ten", "    - Inner", "      1. Innermost", "11. Eleven"])
        XCTAssertEqual(markdown([("\t◦\tInner", [true, false])]), ["   - Inner"], "its outer line is not there")
    }

    /// A line inside a list that is Markdown already is indented to the
    /// text of the item it belongs to.
    func testListsGoOnAfterMarkdown() {
        let cases: [(earlier: String, levels: [Bool], markdown: String)] = [
            ("10. Outer\n", [true, false], "    - "), ("10. Outer\n\n", [true, false], "    - "),
            ("- Outer\n", [false, false], "  - "), ("10. Outer\n    - Inner\n", [true, false, false], "      - "),
            ("10. Outer\n    - Inner\n", [true, false], "    - "), ("10. Outer\n    - Inner\n", [false], "- "),
            ("1. One\nHello\n", [true, false], "   - "), ("", [true, false], "   - "),
            // Lines that go on with an item, and ones that end the list.
            ("10. Outer\n    More\n", [true, false], "    - "), ("10. Outer\nMore\n", [true, false], "    - "),
            ("10. Outer\n\n    More\n\n", [true, false], "    - "), ("10. Outer\n\tMore\n", [true, false], "    - "),
            ("10. Outer\n    - Inner\n\n    More\n", [true, false, false], "      - "),
            ("10. Outer\n\nMore\n", [true, false], "   - "), ("10. Outer\n# More\n", [true, false], "   - "),
            ("10. Outer\n\nMore\n\n- Other\n", [false, false], "  - "),
            ("10. Outer\n***\nMore\n", [true, false], "   - "), ("10. Outer\n---\nMore\n", [true, false], "   - "),
            ("10. Outer\n* * *\nMore\n", [true, false], "   - "), ("10. Outer\n___\n", [true, false], "   - "),
            ("10. Outer\n    ---\n    More\n", [true, false], "    - "), ("10. Outer\n--\n", [true, false], "    - "),
        ]
        for (earlier, levels, markdown) in cases {
            var markers: TextListMarkers = TextListMarkers(after: earlier)
            XCTAssertEqual(markers.next("\t◦\tInner", levels: levels)?.markdown, markdown, "\(earlier) \(levels)")
        }
    }

    /// The indent of a line that is Markdown is worked out again.
    func testAWrittenLineIsIndentedAgain() {
        var markers: TextListMarkers = TextListMarkers()
        XCTAssertEqual(markers.next("\t10.\tOuter", levels: [true])?.markdown, "10. ")
        let inner: (length: Int, markdown: String)? = markers.next("   - Inner", levels: [true, false])
        XCTAssertEqual(inner?.markdown, "    - ")
        XCTAssertEqual(inner?.length, 5)
        XCTAssertEqual(markers.next("     2. Innermost", levels: [true, false, true])?.markdown, "      2. ")
    }

    /// Lines between two of a list keep it open or end it.
    func testLinesBetweenItems() {
        for (between, isOpen) in [
            ("", true), ("\n", true), ("More\n", true), ("    More\n", true), ("\n    More\n", true),
            ("\nMore\n", false), ("---\n", false), ("\nMore\n- Other\n", false), ("11. Next\n", false),
            ("    - Inner\n", true),
        ] {
            var markers: TextListMarkers = TextListMarkers()
            _ = markers.next("\t10.\tOuter", levels: [true])
            XCTAssertEqual(markers.skip(between), isOpen, between)
        }
    }

    /// Items are told from other lines.
    func testItems() {
        for item in ["- One", "* One", "  + One", "1. One", "12) One", "\t1.\tOne", "\t\t•\tOne", "\ta)\tOne", "\tiv.\tOne"] {
            XCTAssertTrue(TextListMarkers.isItem(item), item)
        }
        for other in ["", "One", "-One", "1.5 km", "\tOne", "2026 was good", "**One**", "\tThanks\tSam", "\tA\tB", "---", "- - -", "* * *"] {
            XCTAssertFalse(TextListMarkers.isItem(other), other)
        }
    }

    /// A line without a marker between tabs stays.
    func testOtherLinesStay() {
        XCTAssertEqual(markdown([("One", [true]), ("\tTwo", [false]), ("\t1.\tThree", [])]), ["One", "\tTwo", "\t1.\tThree"])
    }
}
