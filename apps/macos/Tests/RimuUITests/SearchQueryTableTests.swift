import Foundation
import XCTest

@testable import RimuUI

/// The chips against the core's query language: every row says what the core
/// does with a query (`crates/rimu-search/README.md`, "Query syntax", and the
/// tests of its `query.rs`, `sizes.rs` and `dates.rs`) and which chips that
/// leaves. A chip may only stand for a filter that holds on its own.
final class SearchQueryTableTests: XCTestCase {
    /// One query and the chips it gets.
    private struct Row {
        /// The query as typed.
        let query: String
        /// The labels of its chips.
        let chips: [String]
    }

    /// The chips of a query.
    ///
    /// - Parameter query: The query.
    /// - Returns: The query chips, without the grey ones.
    private func chips(_ query: String) -> [FilterChip] {
        FilterChips.chips(text: query, corrections: [], accountCount: 2).query
    }

    /// Check rows: the labels, and that every chip's range is what it shows.
    ///
    /// - Parameters:
    ///   - rows: The rows.
    ///   - line: The calling line.
    private func check(_ rows: [Row], line: UInt = #line) {
        for row in rows {
            let found: [FilterChip] = chips(row.query)
            XCTAssertEqual(found.map { $0.operatorLabel + $0.value }, row.chips, row.query, line: line)
            for chip in found {
                // Taken out, the chip alone is gone and the others stay.
                guard case .query(_, let token, let value) = chip.kind else {
                    XCTFail("no correction was given", line: line)
                    continue
                }
                let units: [UInt16] = Array(row.query.utf16)
                XCTAssertEqual(chips(String(decoding: units[token], as: UTF16.self)).count, 1, row.query, line: line)
                XCTAssertTrue(token.lowerBound < value.lowerBound && value.upperBound <= token.upperBound, row.query, line: line)
                let rest: String = FilterChipEdits.removing(token, from: row.query).text
                let others: [String] = found.filter { $0 != chip }.map { $0.operatorLabel + $0.value }
                XCTAssertEqual(chips(rest).map { $0.operatorLabel + $0.value }, others, "\(row.query) without \(chip.value)", line: line)
            }
        }
    }

    /// The filters of size, age, label, Bcc and state.
    func testNewFilters() {
        check([
            Row(query: "bcc:anna label:Old-Work", chips: ["bcc:anna", "label:Old-Work"]),
            Row(query: #"label:"a b" -label:x"#, chips: ["label:a b"]),
            Row(query: "larger:5m size:200KB smaller:1234", chips: ["larger:5m", "larger:200KB", "smaller:1234"]),
            Row(query: "older_than:3m newer_than:2D", chips: ["older_than:3m", "newer_than:2D"]),
            Row(query: "newer:2024-03 older:7d", chips: ["after:2024-03", "before:7d"]),
            Row(query: "is:answered is:replied is:Forwarded is:snoozed", chips: ["is:answered", "is:replied", "is:Forwarded", "is:snoozed"]),
            Row(query: "in:snoozed", chips: ["in:snoozed"]),
        ])
    }

    /// Values the core reads as text.
    func testValuesTheCoreDoesNotAccept() {
        let sizes: [String] = ["big", "m", "-5m", "+5m", "1.5m", "5x", "5mbm", "5m5", "99999999999999999999", "99999999999999999m", "٥m"]
        let ages: [String] = ["3", "d", "soon", "-2d", "+2d", "1.5y", "2h", "101y", "1201m", "5215w", "40000d", "99999999999999999999y", "3м"]
        check(sizes.flatMap { [Row(query: "larger:" + $0, chips: []), Row(query: "smaller:" + $0, chips: [])] })
        check(ages.flatMap { [Row(query: "older_than:" + $0, chips: []), Row(query: "newer_than:" + $0, chips: [])] })
        check([
            Row(query: "older:soon newer:3m is:important", chips: []),
            Row(query: #"larger:"5 m" older_than:"2 d""#, chips: []),
            Row(query: "larger:18446744073709551615", chips: []),
            Row(query: "smaller:18446744073709551615", chips: ["smaller:18446744073709551615"]),
            Row(query: "larger:0 newer_than:0d older_than:100y older_than:1200m", chips: ["larger:0", "newer_than:0d", "older_than:100y", "older_than:1200m"]),
        ])
    }

    /// Groups, alone, inside each other and behind an operator.
    func testGroups() {
        check([
            Row(query: "(from:anna OR is:starred) in:work", chips: ["in:work"]),
            Row(query: "(in:inbox is:unread) report", chips: []),
            Row(query: "a (b (from:anna has:attachment) c) to:mira", chips: ["to:mira"]),
            Row(query: "to:mira -(is:read label:work)", chips: ["to:mira"]),
            Row(query: "to:mira NOT ((in:spam) x)", chips: ["to:mira"]),
            Row(query: #"(subject:"a (b" from:anna) to:mira"#, chips: ["to:mira"]),
            Row(query: #"("a) b" from:anna) to:mira"#, chips: ["to:mira"]),
            Row(query: "bcc:(anna OR bob) to:mira", chips: ["to:mira"]),
            Row(query: "( from:anna ) to:mira", chips: ["to:mira"]),
            Row(query: "label:(old) in:Work(old) size:5m", chips: ["label:(old)", "in:Work(old)", "larger:5m"]),
        ])
    }

    /// What an `OR` joins, words, filters and groups, has no chip.
    func testAlternatives() {
        check([
            Row(query: "from:anna OR from:bob to:mira", chips: ["to:mira"]),
            Row(query: "is:unread OR (from:anna to:bob) in:work", chips: ["in:work"]),
            Row(query: "(from:anna to:bob) OR is:unread in:work", chips: ["in:work"]),
            Row(query: #"from:"anna"OR x to:mira"#, chips: ["to:mira"]),
            Row(query: "to:mira from:anna in:work is:read OR bob", chips: ["to:mira", "in:work"]),
            Row(query: #"a OR "" from:anna to:mira"#, chips: ["to:mira"]),
            Row(query: #""OR" from:anna"#, chips: ["from:anna"]),
            Row(query: "NOT -OR from:anna to:mira", chips: ["to:mira"]),
            Row(query: "-OR from:anna", chips: ["from:anna"]),
        ])
    }

    /// Parentheses and quotes that do not match.
    func testBrokenQueries() {
        check([
            // Still open: the core reads "(from:anna" as a word, the rest as filters.
            Row(query: "(from:anna in:work", chips: ["in:work"]),
            Row(query: "from:(anna in:work", chips: ["from:(anna", "in:work"]),
            Row(query: "((((from:anna in:work", chips: ["in:work"]),
            // Closed, but no group: without one word it could become one.
            Row(query: "from:(anna in:work bob) to:mira", chips: ["to:mira"]),
            Row(query: "(a from:bob), to:mira", chips: ["to:mira"]),
            Row(query: "(OR from:bob a) to:mira", chips: ["to:mira"]),
            Row(query: #"(a from:x"y in:work) to:mira"#, chips: []),
            // One too many: part of the value, or of a word.
            Row(query: "in:work) to:mira", chips: ["in:work)", "to:mira"]),
            Row(query: "is:unread) older_than:3m) larger:5m) to:mira", chips: ["to:mira"]),
            Row(query: ") ( )( to:mira", chips: ["to:mira"]),
            Row(query: "() from:() to:mira", chips: ["to:mira"]),
            // Quotes.
            Row(query: #"from:"anna in:work"#, chips: ["from:anna in:work"]),
            Row(query: #"from:"anna"in:work"#, chips: ["from:anna", "in:work"]),
            Row(query: #"x"y in:work z" to:mira"#, chips: ["in:work", "to:mira"]),
            Row(query: #"from:"" in:"" label:" ""#, chips: []),
            Row(query: #"" from:anna"#, chips: []),
            // Signs without a word.
            Row(query: "- from:anna NOT", chips: ["from:anna"]),
            Row(query: "NOT -from:anna NOT in:work", chips: []),
            Row(query: "NOT from:((anna to:mira", chips: ["to:mira"]),
            Row(query: "NOT NOT in:work", chips: ["in:work"]),
            Row(query: "from: anna : ::", chips: []),
        ])
    }

    /// The 21st group is punctuation, as in the core, and many open ones are read in time.
    func testDepth() {
        for depth in [20, 21, 300] {
            let query: String = String(repeating: "(", count: depth) + "from:anna" + String(repeating: ")", count: depth) + " to:mira"
            check([Row(query: query, chips: ["to:mira"])])
        }
        check([Row(query: String(repeating: "( ", count: 2_000) + "to:mira", chips: ["to:mira"])])
    }
}
