import RimuCore
import XCTest

@testable import RimuUI

/// A read of a search held against the listed results.
final class SearchReadTests: XCTestCase {
    /// Rows of messages.
    ///
    /// - Parameter ids: The messages.
    /// - Returns: Their rows, in that order.
    private func rows(_ ids: [UInt64]) -> [MessageRow] {
        ids.map { FakeMailService.row(id: $0, read: true) }
    }

    /// A read that found some messages.
    ///
    /// - Parameters:
    ///   - ids: The messages.
    ///   - offset: How many results are before them.
    ///   - reachesEnd: Whether there are none after them.
    /// - Returns: The read.
    private func read(_ ids: [UInt64], from offset: Int = 0, reachesEnd: Bool = false) -> SearchRead {
        SearchRead(rows: rows(ids), offset: offset, reachesEnd: reachesEnd)
    }

    /// A window goes on from the list when it begins with a listed row and brings something new.
    func testWhetherItGoesOn() {
        let listed: [MessageRow] = rows([1, 2, 3])
        XCTAssertTrue(read([3, 4], from: 2).goesOn(from: listed))
        XCTAssertFalse(read([4, 5], from: 2).goesOn(from: listed), "3 left, or is further up")
        XCTAssertFalse(read([2, 3], from: 2).goesOn(from: listed), "two arrived above")
        XCTAssertFalse(read([], from: 2, reachesEnd: true).goesOn(from: listed))
    }

    /// New rows go before the listed one they rank above, the others to the end; rows not found stay in their place.
    func testMerging() {
        let listed: [MessageRow] = rows([1, 2, 3])
        XCTAssertEqual(read([3, 4, 5], from: 2).merged(into: listed).map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(read([7, 2, 8, 3, 4]).merged(into: listed).map(\.id), [1, 7, 2, 8, 3, 4])
        XCTAssertEqual(read([4, 5]).merged(into: listed).map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(read([]).merged(into: listed).map(\.id), [1, 2, 3])
        XCTAssertEqual(read([1, 2]).merged(into: []).map(\.id), [1, 2])
    }

    /// A listed row that is read again is what it is now, in its place, with the excerpt it had when the new one has none.
    func testMergingARowThatChanged() {
        var listed: [MessageRow] = rows([1, 2, 3])
        listed[1].mailboxId = 10
        listed[1].snippet = [SnippetPart(text: "old", highlighted: true)]
        listed[1].meaningOnly = true
        var current: MessageRow = rows([2])[0]
        current.mailboxId = 12
        current.isStarred = true
        var merged: [MessageRow] = SearchRead(rows: [current], offset: 0, reachesEnd: false).merged(into: listed)
        XCTAssertEqual(merged.map(\.id), [1, 2, 3])
        XCTAssertEqual(merged[1].mailboxId, 12)
        XCTAssertTrue(merged[1].isStarred)
        XCTAssertEqual(merged[1].snippet, listed[1].snippet)
        XCTAssertTrue(merged[1].meaningOnly)

        current.snippet = [SnippetPart(text: "new", highlighted: false)]
        merged = SearchRead(rows: [current], offset: 0, reachesEnd: false).merged(into: listed)
        XCTAssertEqual(merged[1], current)
    }

    /// A row is gone when all results were read and it is not among them;
    /// else it can be further down, also when one listed after it is found.
    func testWhatIsGone() {
        let listed: [MessageRow] = rows([1, 2, 3])
        XCTAssertEqual(read([1, 3, 4]).gone(from: listed), [])
        XCTAssertEqual(read([3, 4], from: 2, reachesEnd: true).gone(from: listed), [], "the first ones were not read")
        XCTAssertEqual(read([7, 1], reachesEnd: true).gone(from: listed), [2, 3])
    }

    /// The listed rows that are not found are counted as far as the read says something about them.
    func testCountingTheKeptRows() {
        let listed: [MessageRow] = rows([1, 2, 3, 4])
        XCTAssertEqual(read([1, 2, 3, 4, 5]).keptCount(in: listed), 0)
        XCTAssertEqual(read([2, 4, 5]).keptCount(in: listed), 2)
        XCTAssertEqual(read([4, 5], from: 1).keptCount(in: listed), 2, "two of the three before 4")
        XCTAssertEqual(read([7, 1, 2]).keptCount(in: listed), 0, "3 and 4 can be further down")
        XCTAssertEqual(read([1, 2], reachesEnd: true).keptCount(in: listed), 2)
        XCTAssertEqual(read([], reachesEnd: true).keptCount(in: listed), 4)
        XCTAssertEqual(read([7, 8]).keptCount(in: listed), 0)
    }
}
