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

    /// A line without a marker between tabs stays.
    func testOtherLinesStay() {
        XCTAssertEqual(markdown([("One", [true]), ("\tTwo", [false]), ("\t1.\tThree", [])]), ["One", "\tTwo", "\t1.\tThree"])
    }
}
