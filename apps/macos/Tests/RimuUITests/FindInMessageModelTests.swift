import XCTest

@testable import RimuUI

/// The find bar's state: counting through several messages, stepping around
/// the ends, and bodies that come and go while the bar is open.
@MainActor
final class FindInMessageModelTests: XCTestCase {
    /// A body whose text is a list of words.
    @MainActor
    private final class FakeBody: FindableBody {
        /// The words.
        var words: [String]
        /// What was searched for, in order.
        var queries: [String] = []
        /// The current match.
        var current: Int?
        /// Whether the last current match was scrolled to.
        var revealed: Bool = false
        /// How often the marks were taken away.
        var ends: Int = 0

        /// Make a body.
        ///
        /// - Parameter words: Its words.
        init(_ words: String...) {
            self.words = words
        }

        func markMatches(of query: String) async -> Int {
            queries.append(query)
            current = nil
            await Task.yield()
            return words.filter { $0.contains(query) }.count
        }

        func showMatch(_ index: Int?, reveals: Bool) async {
            current = index
            revealed = reveals
        }

        func endFind() async {
            current = nil
            ends += 1
        }
    }

    /// Make a model over bodies with the ids 1, 2, ….
    ///
    /// - Parameter bodies: The bodies, first message first.
    /// - Returns: The model, its bar closed.
    private func makeModel(_ bodies: FakeBody...) -> FindInMessageModel {
        let model: FindInMessageModel = FindInMessageModel()
        let ids: [UInt64] = bodies.indices.map { UInt64($0 + 1) }
        model.order = { ids }
        for (id, body) in zip(ids, bodies) {
            model.bodyIsReady(body, for: id)
        }
        return model
    }

    /// Nothing is said before something was typed; the first match is the current one; both ways go around.
    func testCountsThroughTheMessagesAndGoesAround() async {
        let first: FakeBody = FakeBody("invoice", "other", "invoices")
        let second: FakeBody = FakeBody("other")
        let third: FakeBody = FakeBody("invoice")
        let model: FindInMessageModel = makeModel(first, second, third)
        model.open()
        await model.finishedSearching()
        XCTAssertTrue(model.isOpen)
        XCTAssertNil(model.status)
        XCTAssertFalse(model.canStep)

        model.setQuery("invoice")
        await model.finishedSearching()
        XCTAssertEqual(model.status, "1 of 3")
        XCTAssertEqual(first.current, 0)
        XCTAssertTrue(first.revealed)

        await model.step(by: 1)
        XCTAssertEqual(model.status, "2 of 3")
        await model.step(by: 1)
        XCTAssertEqual(model.status, "3 of 3")
        XCTAssertNil(first.current, "only one match is the current one")
        XCTAssertEqual(third.current, 0)
        await model.step(by: 1)
        XCTAssertEqual(model.status, "1 of 3")
        await model.step(by: -1)
        XCTAssertEqual(model.status, "3 of 3")
    }

    /// "No matches", with nowhere to go; blank words say nothing.
    func testNoMatches() async {
        let body: FakeBody = FakeBody("other")
        let model: FindInMessageModel = makeModel(body)
        model.open()
        model.setQuery("invoice")
        await model.finishedSearching()
        XCTAssertEqual(model.status, "No matches")
        XCTAssertFalse(model.canStep)
        await model.step(by: 1)
        XCTAssertNil(model.current)
        model.setQuery("  ")
        await model.finishedSearching()
        XCTAssertNil(model.status)
        XCTAssertEqual(body.ends, 1, "the marks go with the words")
    }

    /// Only the last words typed are left marked, also right after Return.
    func testFastTyping() async {
        let body: FakeBody = FakeBody("invoice", "invoice")
        let model: FindInMessageModel = makeModel(body)
        model.open()
        for text in ["i", "in", "inv"] {
            model.setQuery(text)
        }
        await model.step(by: 1)
        XCTAssertEqual(body.queries.last, "inv")
        XCTAssertEqual(model.status, "2 of 2")
    }

    /// Closing takes the marks away and keeps the words; opening again finds them again and asks for the keyboard.
    func testCloseAndOpenAgain() async {
        let body: FakeBody = FakeBody("invoice")
        let model: FindInMessageModel = makeModel(body)
        model.open()
        model.setQuery("invoice")
        await model.finishedSearching()
        let requests: Int = model.focusRequests
        model.close()
        XCTAssertFalse(model.isOpen)
        XCTAssertNil(model.status)
        model.open()
        await model.finishedSearching()
        XCTAssertEqual(body.ends, 1)
        XCTAssertEqual(body.current, 0, "marked again after the marks were taken away")
        XCTAssertEqual(model.status, "1 of 1")
        XCTAssertGreaterThan(model.focusRequests, requests)
        model.reset()
        XCTAssertEqual(model.query, "")
        XCTAssertFalse(model.isOpen)
    }

    /// A message expanded meanwhile is counted in its place; one that is collapsed is not counted any more.
    func testBodiesComeAndGo() async {
        let first: FakeBody = FakeBody("invoice")
        let second: FakeBody = FakeBody("invoice")
        let model: FindInMessageModel = FindInMessageModel()
        model.order = { [1, 2] }
        model.bodyIsReady(second, for: 2)
        model.open()
        model.setQuery("invoice")
        await model.finishedSearching()
        XCTAssertEqual(model.status, "1 of 1")

        model.bodyIsReady(first, for: 1)
        await model.finishedSearching()
        XCTAssertEqual(model.status, "2 of 2", "the reader stays where they are")
        XCTAssertNil(first.current)

        model.bodyIsGone(second, for: 2)
        for _ in 0..<20 where model.total != 1 {
            await Task.yield()
        }
        XCTAssertEqual(model.status, "1 of 1")
        XCTAssertEqual(first.current, 0)
        XCTAssertFalse(first.revealed, "collapsing a message does not scroll the pane")
    }

    /// A document that loads after the words were typed is searched, and shown.
    func testBodyThatLoadsLate() async {
        let body: FakeBody = FakeBody("invoice")
        let model: FindInMessageModel = FindInMessageModel()
        model.order = { [1] }
        model.open()
        model.setQuery("invoice")
        await model.finishedSearching()
        XCTAssertNil(model.status, "not known yet")
        model.bodyIsReady(body, for: 1)
        await model.finishedSearching()
        XCTAssertEqual(model.status, "1 of 1")
        XCTAssertTrue(body.revealed)
    }

    /// A body that was replaced and says so late takes nothing of the new one's away.
    func testLateGoodbye() async {
        let old: FakeBody = FakeBody("invoice")
        let new: FakeBody = FakeBody("invoice", "invoice")
        let model: FindInMessageModel = makeModel(old)
        model.open()
        model.setQuery("invoice")
        await model.finishedSearching()
        model.bodyIsReady(new, for: 1)
        model.bodyIsGone(old, for: 1)
        await model.finishedSearching()
        XCTAssertEqual(model.status, "1 of 2")
        XCTAssertEqual(new.current, 0)
    }
}
