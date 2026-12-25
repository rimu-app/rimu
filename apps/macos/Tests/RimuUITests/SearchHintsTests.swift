import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The search field's hint panel (Figma "Search, operator hints with the new filters" 662:96739,
/// "Search, completing a person" 156:18540, "Search, date values" 156:19008).
final class SearchHintsTests: XCTestCase {
    /// Fixed sources: two accounts with a few mailboxes.
    private let sources: SearchHintSources = SearchHintSources(
        mailboxes: [
            SearchHintSources.Mailbox(name: "INBOX", accountEmail: "me@work.example"),
            SearchHintSources.Mailbox(name: "Archive", accountEmail: "me@work.example"),
            SearchHintSources.Mailbox(name: "Clients/Acme Corp", accountEmail: "me@work.example"),
            SearchHintSources.Mailbox(name: "Archive", accountEmail: "me@home.example"),
        ],
        accountEmails: ["me@work.example", "me@home.example"],
        people: [Person(name: "Anna Petrova", email: "anna@petrova.studio")]
    )

    /// 28 November 2026, noon UTC, in UTC.
    private let now: Date = Date(timeIntervalSince1970: 1_795_867_200)
    /// A UTC Gregorian calendar.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// The list for a text with the caret at its end.
    private func list(_ text: String) -> SearchHintList? {
        SearchHints.list(for: SearchHints.context(text: text, caret: text.utf16.count), sources: sources, now: now, calendar: calendar, text: text)
    }

    // MARK: Tokens

    /// The token under the caret runs from the last space before it to the next space; quotes keep spaces inside.
    func testTokenAtCaret() {
        XCTAssertEqual(SearchHints.token(in: "invoice fr", caret: 10), SearchToken(start: 8, end: 10, text: "fr"))
        XCTAssertEqual(SearchHints.token(in: "invoice fr", caret: 8), SearchToken(start: 8, end: 10, text: "fr"))
        XCTAssertEqual(SearchHints.token(in: "invoice ", caret: 8), SearchToken(start: 8, end: 8, text: ""))
        XCTAssertEqual(SearchHints.token(in: "in:\"Clients/Ac", caret: 14), SearchToken(start: 0, end: 14, text: "in:\"Clients/Ac"))
        XCTAssertEqual(SearchHints.token(in: "a b", caret: 1), SearchToken(start: 0, end: 1, text: "a"))
    }

    /// The context: empty, an operator prefix, or an operator with a partial value.
    func testContexts() {
        XCTAssertEqual(SearchHints.context(text: "", caret: 0), .operators(prefix: ""))
        XCTAssertEqual(SearchHints.context(text: "invoice ", caret: 8), .operators(prefix: ""))
        XCTAssertEqual(SearchHints.context(text: "fr", caret: 2), .operators(prefix: "fr"))
        XCTAssertEqual(SearchHints.context(text: "-fr", caret: 3), .operators(prefix: "fr"))
        XCTAssertEqual(SearchHints.context(text: "from:an", caret: 7), .value(operator: "from", partial: "an"))
        XCTAssertEqual(SearchHints.context(text: "IN:\"Cli", caret: 7), .value(operator: "in", partial: "Cli"))
        XCTAssertEqual(SearchHints.context(text: "https://x", caret: 9), .none)
    }

    // MARK: Lists

    /// The empty field shows every operator row of the frame, in order, the first selected.
    func testOperatorListOnEmpty() throws {
        let list: SearchHintList = try XCTUnwrap(self.list(""))
        XCTAssertEqual(list.header, "FILTERS")
        XCTAssertEqual(list.mode, .operators)
        XCTAssertEqual(list.rows.map(\.chips), [
            ["from:anna"], ["to:mira"], ["bcc:mira"], ["subject:invoice"], ["has:attachment"], ["filename:pdf"],
            ["after:2026-11", "before:2026-12"], ["older_than:3m", "newer_than:2d"], ["larger:5m", "smaller:200k"],
            ["in:archive"], ["account:work"], ["is:unread", "is:starred"], ["is:answered", "is:forwarded"], ["is:snoozed"],
            ["\"exact phrase\""], ["-word"], ["a OR b"], ["(a OR b) -c"],
        ])
        XCTAssertEqual(list.rows.map(\.detail), [
            "From a person", "To or Cc", "In Bcc", "In the subject", "With an attachment", "Attachment name", "Between dates",
            "By age", "By size", "In a folder or label", "One account", "Unread or starred", "Answered or forwarded", "Snoozed",
            "Words in this order", "Without this word", "Either one", "Grouped",
        ])
    }

    /// A prefix shows the operators starting with it; anything else closes the panel.
    func testPrefixMatch() {
        XCTAssertEqual(list("fr")?.rows.map(\.chips), [["from:anna"]])
        XCTAssertEqual(list("bc")?.rows.map(\.chips), [["bcc:mira"]])
        XCTAssertEqual(list("ol")?.rows.map(\.chips), [["older_than:3m", "newer_than:2d"]])
        XCTAssertEqual(list("sm")?.rows.map(\.chips), [["larger:5m", "smaller:200k"]])
        XCTAssertEqual(list("a")?.rows.map(\.chips), [["after:2026-11", "before:2026-12"], ["account:work"]])
        XCTAssertEqual(list("be")?.rows.map(\.chips), [["after:2026-11", "before:2026-12"]])
        XCTAssertNil(list("invoice"))
        XCTAssertEqual(list("from")?.rows.map(\.chips), [["from:anna"]])
    }

    /// from:, to:, cc: and bcc: list people with the header PEOPLE.
    func testPeople() throws {
        for op in ["from", "to", "cc", "bcc"] {
            let list: SearchHintList = try XCTUnwrap(self.list("\(op):an"))
            XCTAssertEqual(list.header, "PEOPLE")
            XCTAssertEqual(list.mode, .values)
            XCTAssertEqual(list.rows.map(\.person), [SearchHintRow.PersonLine(name: "Anna Petrova", email: "anna@petrova.studio")])
        }
    }

    /// after: and before: list the frame's date values for today.
    func testDateValues() throws {
        let after: SearchHintList = try XCTUnwrap(list("after:"))
        XCTAssertEqual(after.header, "AFTER")
        XCTAssertEqual(after.rows.map(\.chips), [["today"], ["yesterday"], ["7d"], ["30d"], ["2026-11"], ["2026-11-28"], ["2026"]])
        XCTAssertEqual(after.rows.map(\.detail), [nil, nil, "Last 7 days", "Last 30 days", "A month", "A day", "A year"])
        XCTAssertEqual(list("before:y")?.header, "BEFORE")
        XCTAssertEqual(list("before:y")?.rows.map(\.chips), [["yesterday"]])
        XCTAssertEqual(list("after:2026-1")?.rows.map(\.chips), [["2026-11"], ["2026-11-28"]])
    }

    /// in: lists every mailbox name once plus "all"; account: limits it to that account.
    func testFolderValues() throws {
        XCTAssertEqual(list("in:")?.rows.map(\.chips), [["all"], ["INBOX"], ["Archive"], ["Clients/Acme Corp"]])
        XCTAssertEqual(list("in:a")?.rows.map(\.chips), [["all"], ["Archive"], ["Clients/Acme Corp"]])
        XCTAssertEqual(list("account:home in:")?.rows.map(\.chips), [["all"], ["Archive"]])
        XCTAssertNil(list("in:")?.header)
    }

    /// account:, is: and has: list their values.
    func testOtherValues() {
        XCTAssertEqual(list("account:")?.rows.map(\.chips), [["me@work.example"], ["me@home.example"]])
        XCTAssertEqual(
            list("is:")?.rows.map(\.chips), [["unread"], ["read"], ["starred"], ["answered"], ["forwarded"], ["snoozed"]])
        XCTAssertEqual(list("is:s")?.rows.map(\.chips), [["starred"], ["snoozed"]])
        XCTAssertEqual(list("has:")?.rows.map(\.chips), [["attachment"]])
        // A value typed in full has nothing left to complete.
        XCTAssertNil(list("has:attachment"))
    }

    // MARK: Insertion and completion

    /// Choosing an operator inserts only its operator part at the token, caret after it.
    func testOperatorInsertion() throws {
        let rows: [SearchHintRow] = try XCTUnwrap(list("")).rows
        func insert(_ id: String, into text: String = "", caret: Int = 0) throws -> SearchEdit {
            let row: SearchHintRow = try XCTUnwrap(rows.first { $0.id == id })
            return SearchHints.choose(row, in: text, caret: caret, context: SearchHints.context(text: text, caret: caret))
        }
        XCTAssertEqual(try insert("from"), SearchEdit(text: "from:", caret: 5))
        XCTAssertEqual(try insert("to"), SearchEdit(text: "to:", caret: 3))
        XCTAssertEqual(try insert("has"), SearchEdit(text: "has:attachment", caret: 14))
        XCTAssertEqual(try insert("dates"), SearchEdit(text: "after:", caret: 6))
        XCTAssertEqual(try insert("is"), SearchEdit(text: "is:", caret: 3))
        XCTAssertEqual(try insert("phrase"), SearchEdit(text: "\"\"", caret: 1))
        XCTAssertEqual(try insert("without"), SearchEdit(text: "-", caret: 1))
        XCTAssertEqual(try insert("or", into: "invoice ", caret: 8), SearchEdit(text: "invoice OR ", caret: 11))
        XCTAssertEqual(try insert("from", into: "invoice ", caret: 8), SearchEdit(text: "invoice from:", caret: 13))
        XCTAssertEqual(try insert("answered"), SearchEdit(text: "is:", caret: 3))
        XCTAssertEqual(try insert("snoozed"), SearchEdit(text: "is:snoozed", caret: 10))
        XCTAssertEqual(try insert("ages"), SearchEdit(text: "older_than:", caret: 11))
        XCTAssertEqual(try insert("group"), SearchEdit(text: "()", caret: 1))
        // A typed prefix is replaced; "be" picks before: of the two-chip row.
        let be: SearchHintRow = try XCTUnwrap(list("be")?.rows.first)
        XCTAssertEqual(SearchHints.choose(be, in: "x be", caret: 4, context: .operators(prefix: "be")), SearchEdit(text: "x before:", caret: 9))
    }

    /// Completing a value replaces the token, quotes values with spaces and adds a space.
    func testValueCompletion() throws {
        func complete(_ text: String, row index: Int) throws -> SearchEdit {
            let caret: Int = text.utf16.count
            let row: SearchHintRow = try XCTUnwrap(list(text)?.rows[index])
            return SearchHints.choose(row, in: text, caret: caret, context: SearchHints.context(text: text, caret: caret))
        }
        XCTAssertEqual(try complete("invoice from:an", row: 0), SearchEdit(text: "invoice from:anna@petrova.studio ", caret: 33))
        XCTAssertEqual(try complete("in:Cl", row: 0), SearchEdit(text: "in:\"Clients/Acme Corp\" ", caret: 23))
        XCTAssertEqual(try complete("-is:u", row: 0), SearchEdit(text: "-is:unread ", caret: 11))
        XCTAssertEqual(try complete("after:7", row: 0), SearchEdit(text: "after:7d ", caret: 9))
    }

    // MARK: Keys

    /// An open operator panel: arrows move, Enter inserts, Tab passes, Esc closes; a second Esc passes.
    func testOperatorPanelKeys() throws {
        var panel: SearchHintPanel = SearchHintPanel()
        panel.show(try XCTUnwrap(list("")))
        XCTAssertEqual(panel.selected, 0)
        XCTAssertEqual(panel.handle(.down), .handled)
        XCTAssertEqual(panel.selected, 1)
        XCTAssertEqual(panel.handle(.up), .handled)
        XCTAssertEqual(panel.handle(.up), .handled)
        XCTAssertEqual(panel.selected, 0)
        XCTAssertEqual(panel.handle(.enter), .choose(0))
        XCTAssertEqual(panel.handle(.tab), .passThrough)
        XCTAssertEqual(panel.handle(.escape), .handled)
        XCTAssertFalse(panel.isOpen)
        XCTAssertEqual(panel.handle(.escape), .passThrough)
        XCTAssertEqual(panel.handle(.down), .passThrough)
        XCTAssertEqual(panel.handle(.enter), .runSearch)
    }

    /// A value panel: Enter and Tab both complete the highlighted value.
    func testValuePanelKeys() throws {
        var panel: SearchHintPanel = SearchHintPanel()
        panel.show(try XCTUnwrap(list("is:")))
        XCTAssertEqual(panel.handle(.down), .handled)
        XCTAssertEqual(panel.handle(.tab), .choose(1))
        XCTAssertEqual(panel.handle(.enter), .choose(1))
        XCTAssertEqual(panel.handle(.escape), .handled)
        XCTAssertEqual(panel.handle(.enter), .runSearch, "with the panel closed Enter searches what is typed")
    }

    /// Without a panel, Arrow Down goes to the results and Enter runs the search.
    func testClosedPanelKeys() {
        var panel: SearchHintPanel = SearchHintPanel()
        XCTAssertEqual(panel.handle(.down), .passThrough)
        XCTAssertEqual(panel.handle(.up), .passThrough)
        XCTAssertEqual(panel.handle(.tab), .passThrough)
        XCTAssertEqual(panel.handle(.escape), .passThrough)
        XCTAssertEqual(panel.handle(.enter), .runSearch)
    }

    /// Esc keeps the panel closed until the text changes.
    func testDismissLastsUntilTyping() throws {
        var panel: SearchHintPanel = SearchHintPanel()
        let operators: SearchHintList = try XCTUnwrap(list(""))
        panel.show(operators)
        _ = panel.handle(.escape)
        panel.update(operators, textChanged: false)
        XCTAssertFalse(panel.isOpen)
        panel.update(operators, textChanged: true)
        XCTAssertTrue(panel.isOpen)
        panel.update(nil, textChanged: true)
        XCTAssertFalse(panel.isOpen)
    }

    /// Every sort maps to the core's order, with the menu's titles.
    func testSortTitles() {
        XCTAssertEqual(SearchResultsSort.allCases.map(\.title), ["Relevance", "Newest first", "Oldest first"])
        XCTAssertEqual(SearchResultsSort.allCases.map(\.core), [.relevance, .newestFirst, .oldestFirst])
    }
}
