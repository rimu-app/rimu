import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The hint panel inside groups in parentheses, and for the filters of size,
/// age, label and Bcc.
final class SearchGroupHintsTests: XCTestCase {
    /// Two accounts with a few mailboxes and a person.
    private let sources: SearchHintSources = SearchHintSources(
        mailboxes: [
            SearchHintSources.Mailbox(name: "INBOX", accountEmail: "me@work.example"),
            SearchHintSources.Mailbox(name: "Plans (old)", accountEmail: "me@work.example"),
            SearchHintSources.Mailbox(name: "Archive", accountEmail: "me@home.example"),
            SearchHintSources.Mailbox(name: "Say \"hi\"", accountEmail: "me@home.example"),
        ],
        accountEmails: ["me@work.example", "me@home.example"],
        people: [Person(name: "Anna Petrova", email: "anna@petrova.studio")]
    )

    /// The context and the list at a caret, written as `|` in the text.
    ///
    /// - Parameter marked: The text with its caret.
    /// - Returns: The text, the caret, the context and the list.
    private func hints(_ marked: String) -> (text: String, caret: Int, context: SearchHintContext, list: SearchHintList?) {
        let caret: Int = marked.prefix { $0 != "|" }.utf16.count
        let text: String = marked.replacingOccurrences(of: "|", with: "")
        let context: SearchHintContext = SearchHints.context(text: text, caret: caret)
        let list: SearchHintList? = SearchHints.list(for: context, sources: sources, now: Date(), calendar: .current, text: text)
        return (text, caret, context, list)
    }

    /// The first chip of every row listed at a caret.
    ///
    /// - Parameter marked: The text with its caret as `|`.
    /// - Returns: The chips; empty when nothing is listed.
    private func values(_ marked: String) -> [String] {
        hints(marked).list?.rows.compactMap(\.chips.first) ?? []
    }

    /// The text after choosing a row, with its caret as `|`.
    ///
    /// - Parameters:
    ///   - marked: The text with its caret.
    ///   - id: The row's id; the first row without one.
    /// - Returns: The new text.
    private func choose(_ marked: String, _ id: String? = nil) throws -> String {
        let (text, caret, context, list): (String, Int, SearchHintContext, SearchHintList?) = hints(marked)
        let row: SearchHintRow = try XCTUnwrap(list?.rows.first { id == nil || $0.id == id }, marked)
        let edit: SearchEdit = SearchHints.choose(row, in: text, caret: caret, context: context)
        let units: [UInt16] = Array(edit.text.utf16)
        return String(decoding: units[..<edit.caret], as: UTF16.self) + "|" + String(decoding: units[edit.caret...], as: UTF16.self)
    }

    /// Operators are offered after an opening parenthesis: all of them, or those that start as typed.
    func testOperatorsInAGroup() throws {
        XCTAssertEqual(hints("(|").context, .groupStart)
        XCTAssertEqual(values("x -(|)").count, SearchHints.operatorRows.count)
        XCTAssertEqual(hints("(fr|").context, .operators(prefix: "fr"))
        XCTAssertEqual(try choose("(fr|)"), "(from:|)")
        XCTAssertEqual(try choose("x -((be|"), "x -((before:|")
        XCTAssertEqual(try choose("(|)", "has"), "(has:attachment|)")
        XCTAssertEqual(try choose("(|)", "group"), "((|))")
        XCTAssertEqual(try choose("|", "group"), "(|)")
        for nothing in ["(a |", "(anna|", "(|anna)", "|(anna)", "(in)|", "(in:x)|", "()|"] {
            XCTAssertNil(hints(nothing).list, nothing)
        }
    }

    /// Completing a value keeps the parentheses around the token and the caret in the group.
    func testValuesInAGroup() throws {
        XCTAssertEqual(try choose("(in:ar|"), "(in:Archive |")
        XCTAssertEqual(try choose("(x OR -in:ar|)"), "(x OR -in:Archive |)")
        XCTAssertEqual(try choose("((is:u|)) y"), "((is:unread |)) y")
        XCTAssertEqual(try choose("(from:an|) y"), "(from:anna@petrova.studio |) y")
        XCTAssertEqual(try choose("in:pl|"), "in:\"Plans (old)\" |", "a parenthesis in a name needs quotes")
        XCTAssertEqual(try choose(#"(in:"Pl|")"#), "(in:\"Plans (old)\" |)")
    }

    /// Behind an operator every word of the group is its value, and no other operator is offered.
    func testAGroupBehindAnOperator() throws {
        XCTAssertEqual(hints("from:(an|)").context, .value(operator: "from", partial: "an"))
        XCTAssertEqual(try choose("from:(an|)"), "from:(anna@petrova.studio |)")
        XCTAssertEqual(try choose("bcc:(bob OR an|"), "bcc:(bob OR anna@petrova.studio |")
        XCTAssertEqual(hints("from:(a OR|").context, .none)
        XCTAssertEqual(hints("subject:(fr|").context, .none)
        XCTAssertEqual(hints("from:(a OR b) fr|").context, .operators(prefix: "fr"))
    }

    /// The accounts of the folder lists: also in groups, but not excluded ones.
    func testAccountsNarrowFoldersInGroups() {
        for text in ["(account:home in:|", "(account:home) in:|", "((account:\"home\") in:|)", "x (in:|) (account:home)"] {
            XCTAssertEqual(values(text), ["all", "Archive"], text)
        }
        for text in ["-account:home in:|", "NOT account:home in:|", "-(account:home x) in:|", "NOT (x (account:home)) in:|"] {
            XCTAssertEqual(values(text), ["all", "INBOX", "Plans (old)", "Archive"], text)
        }
    }

    /// The new operators have values; `label:` has the folders without "all".
    func testNewValues() {
        XCTAssertEqual(values("label:|"), ["INBOX", "Plans (old)", "Archive"])
        XCTAssertEqual(values("older_than:|"), ["1d", "7d", "1m", "3m", "1y"])
        XCTAssertEqual(values("newer_than:7|"), ["7d"])
        XCTAssertEqual(values("larger:|"), ["200k", "1m", "5m", "20m"])
        XCTAssertEqual(values("size:2|"), ["200k", "20m"])
        XCTAssertEqual(values("older:y|"), ["yesterday"])
        XCTAssertEqual(values("folder:ar|"), ["Archive"])
        XCTAssertEqual(hints("subject:x|").context, .none)
    }

    /// Every value offered is one the core accepts.
    func testOfferedValuesAreValid() {
        for op in FilterOperator.allCases where op.hasHintValues && !op.takesPerson {
            let offered: [String] = values(op.name + ":|")
            XCTAssertFalse(offered.isEmpty, op.name)
            for value in offered {
                XCTAssertEqual(FilterOperator.parsed(prefix: op.name, value: value), op, value)
            }
        }
    }

    /// Text without a match for its parentheses or quotes never fails, wherever the caret is.
    func testHostileTexts() {
        for text in ["((((", "))))", "-(-(", "from:((\"a", "\"(\")\"", "a\"b (c\" d)", "🙂(in:\"🙂", "from:(:", "(:)", "-", "\t(\n)"] {
            let length: Int = text.utf16.count
            for caret in 0...length {
                let context: SearchHintContext = SearchHints.context(text: text, caret: caret)
                for row in SearchHints.operatorRows {
                    let edit: SearchEdit = SearchHints.choose(row, in: text, caret: caret, context: context)
                    XCTAssertTrue((0...edit.text.utf16.count).contains(edit.caret), "\(text) at \(caret)")
                }
            }
        }
    }

    /// The rows' height decides whether they scroll in a low window.
    @MainActor
    func testHeightOfRows() {
        XCTAssertEqual(SearchHintRowsView.height(of: SearchHints.operatorRows), Metrics.scaled(32) * 18)
    }
}
