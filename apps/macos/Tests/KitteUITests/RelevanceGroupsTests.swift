import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// The "Best matches" / "Similar in meaning" headings of results by
/// relevance (spec items 11 to 14; Figma 10:352 and the states board).
final class RelevanceGroupsTests: XCTestCase {
    /// A result row.
    ///
    /// - Parameters:
    ///   - id: Message id.
    ///   - meaningOnly: Found by meaning alone.
    /// - Returns: The row.
    private func row(_ id: UInt64, meaningOnly: Bool) -> MessageRow {
        var row: MessageRow = FakeMailService.row(id: id, read: true)
        row.meaningOnly = meaningOnly
        return row
    }

    /// The titles and row ids of the groups.
    ///
    /// - Parameter groups: The groups.
    /// - Returns: One pair per group.
    private func shape(_ groups: [MessageGroup]) -> [String] {
        groups.map { "\($0.title ?? "-"): \($0.rows.map(\.id))" }
    }

    /// Both kinds: word matches under "Best matches", then the rest under "Similar in meaning".
    func testBothKinds() {
        let rows: [MessageRow] = [row(1, meaningOnly: false), row(2, meaningOnly: false), row(3, meaningOnly: true)]
        XCTAssertEqual(shape(RelevanceGroups.group(rows)), ["Best matches: [1, 2]", "Similar in meaning: [3]"])
    }

    /// Only word matches: no headings at all.
    func testOnlyWordMatches() {
        let rows: [MessageRow] = [row(1, meaningOnly: false), row(2, meaningOnly: false)]
        XCTAssertEqual(shape(RelevanceGroups.group(rows)), ["-: [1, 2]"])
    }

    /// Only meaning matches: "Similar in meaning" alone.
    func testOnlyMeaningMatches() {
        XCTAssertEqual(shape(RelevanceGroups.group([row(4, meaningOnly: true)])), ["Similar in meaning: [4]"])
    }

    /// No rows, no groups; a stray word match after meaning matches still goes first.
    func testEmptyAndOutOfOrder() {
        XCTAssertTrue(RelevanceGroups.group([]).isEmpty)
        let rows: [MessageRow] = [row(1, meaningOnly: true), row(2, meaningOnly: false)]
        XCTAssertEqual(shape(RelevanceGroups.group(rows)), ["Best matches: [2]", "Similar in meaning: [1]"])
    }

    /// The list groups by relevance only for results by relevance; date orders keep date headings.
    func testListGroupingFollowsTheOrder() {
        let rows: [MessageRow] = [row(1, meaningOnly: false), row(2, meaningOnly: true)]
        let relevance: [MessageGroup] = MessageGroup.forList(rows, source: .search(query: "x", sort: .relevance), byDay: true)
        XCTAssertEqual(relevance.map(\.title), ["Best matches", "Similar in meaning"])
        let newest: [MessageGroup] = MessageGroup.forList(rows, source: .search(query: "x", sort: .newestFirst), byDay: true)
        XCTAssertFalse(newest.contains { $0.title == "Best matches" || $0.title == "Similar in meaning" })
        XCTAssertNotNil(newest.first?.title, "date headings")
        let mailbox: [MessageGroup] = MessageGroup.forList(rows, source: .mailbox(id: 10), byDay: false)
        XCTAssertEqual(mailbox.map(\.title), [nil])
    }
}
