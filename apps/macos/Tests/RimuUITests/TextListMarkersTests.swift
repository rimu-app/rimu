import RimuCore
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
            return String(repeating: " ", count: start.indent) + start.marker + (line as NSString).substring(from: start.length)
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
        let cases: [(earlier: String, levels: [Bool], indent: Int)] = [
            ("10. Outer\n", [true, false], 4), ("10.\tOuter\n", [true, false], 4), ("100.\tOuter\n", [true, false], 8),
            ("- Outer\n", [false, false], 2), ("10. Outer\n    - Inner\n", [true, false, false], 6),
            ("10. Outer\n    - Inner\n", [true, false], 4), ("10. Outer\n    - Inner\n", [false], 0),
            ("10. Outer\n    More\n", [true, false], 4), ("10. Outer\n\nMore\n", [true, false], 3),
            ("10. Outer\n#\n", [true, false], 3), ("10. Outer\n---\n", [true, false], 3), ("", [true, false], 3),
            ("10. Outer\n", [true, false, false], 6), ("10. \n", [true, false], 4),
            ("- Outer\n\t- Inner\n", [false, false, false], 6),
            ("", [false, false, false], 3), ("10. Outer\n", [true, true, true, false], 7),
        ]
        for (earlier, levels, indent) in cases {
            var markers: TextListMarkers = TextListMarkers(in: openListItems(markdown: earlier))
            XCTAssertEqual(markers.next("\t◦\tInner", levels: levels)?.indent, indent, "\(earlier) \(levels)")
        }
    }

    /// The indent of a line that is Markdown is worked out again.
    func testAWrittenLineIsIndentedAgain() {
        var markers: TextListMarkers = TextListMarkers()
        XCTAssertEqual(markers.next("\t10.\tOuter", levels: [true])?.marker, "10. ")
        let inner: (length: Int, indent: Int, marker: String)? = markers.next("   - Inner", levels: [true, false])
        XCTAssertEqual(inner?.indent, 4)
        XCTAssertEqual(inner?.marker, "- ")
        XCTAssertEqual(inner?.length, 5)
        XCTAssertEqual(markers.next("     2. Innermost", levels: [true, false, true])?.indent, 6)
    }

    /// Items are told from other lines, by the lines before them too.
    func testItems() {
        for item in [
            "- One", "* One", "  + One", "1. One", "12) One", "10.\tOne", "10. ", "10.\n", "-", "\t1.\tOne", "\t\t•\tOne",
            "\ta)\tOne", "\tiv.\tOne",
        ] {
            XCTAssertTrue(TextListMarkers.isItem(item, after: ""), item)
        }
        for other in [
            "", "One", "-One", "1.5 km", "\tOne", "2026 was good", "**One**", "\tThanks\tSam", "\tA\tB", "---", "- - -", "* * *",
        ] {
            XCTAssertFalse(TextListMarkers.isItem(other, after: ""), other)
        }
        for (earlier, line, isItem) in [
            ("Version\n", "10.\n", false), ("Version\n", "10. One\n", false), ("Version\n", "1. One\n", true),
            ("Version\n\n", "10.\n", true), ("9. Previous\n", "10.\n", true), ("- Outer\n", "\t- One\n", true),
            ("- Outer\n", "  10. One\n", false), ("😀\n\n", "- One\n", true), ("- Outer\n", "One\n", false),
        ] {
            XCTAssertEqual(TextListMarkers.isItem(line, after: earlier), isItem, earlier + line)
        }
    }

    /// A line without a marker between tabs stays.
    func testOtherLinesStay() {
        XCTAssertEqual(markdown([("One", [true]), ("\tTwo", [false]), ("\t1.\tThree", [])]), ["One", "\tTwo", "\t1.\tThree"])
    }
}
