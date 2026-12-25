import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The search filter chip bar's pure rules (spec items 1 to 7; Figma
/// "Filter chip" 5:63 and the states board 228:31356).
final class FilterChipsTests: XCTestCase {
    /// The chips for a text, with two accounts and no corrections unless given.
    ///
    /// - Parameters:
    ///   - text: The search text.
    ///   - corrections: The core's corrected words.
    ///   - accounts: How many accounts the app has.
    /// - Returns: The chips.
    private func chips(_ text: String, corrections: [SearchCorrection] = [], accounts: Int = 2) -> FilterChipSet {
        FilterChips.chips(text: text, corrections: corrections, accountCount: accounts)
    }

    /// The "operator: value" labels of chips.
    ///
    /// - Parameter list: The chips.
    /// - Returns: One label per chip.
    private func labels(_ list: [FilterChip]) -> [String] {
        list.map { $0.operatorLabel + $0.value }
    }

    // MARK: Query chips

    /// One chip per operator in order of appearance; words, phrases and exclusions get none.
    func testOperatorChipsInOrder() {
        let set: FilterChipSet = chips(#"from:anna has:attachment after:2026-09 is:unread "q3 report" -draft"#)
        XCTAssertEqual(labels(set.query), ["from:anna", "has:attachment", "after:2026-09", "is:unread"])
        XCTAssertEqual(labels(set.suggestions), ["in:any folder", "account:all"])
    }

    /// Aliases show the canonical operator name; the value is shown as typed, without quotes.
    func testAliasesShowCanonicalNames() {
        let set: FilterChipSet = chips(#"f:anna t:gleb s:"q3 report" att:pdf file:x folder:Work since:7d until:today has:ATT is:flagged"#)
        XCTAssertEqual(
            labels(set.query),
            ["from:anna", "to:gleb", "subject:q3 report", "attachment:pdf", "filename:x", "in:Work", "after:7d", "before:today",
             "has:attachment", "is:flagged"])
    }

    /// Every operator of the spec gets a chip: cc, body and account too.
    func testEveryOperatorGetsAChip() {
        let set: FilterChipSet = chips("cc:mira body:plan account:work in:all")
        XCTAssertEqual(labels(set.query), ["cc:mira", "body:plan", "account:work", "in:all"])
    }

    /// Exclusions, invalid values, unknown operators, bare operators and anything joined by OR get no chip.
    func testNoChipForExclusionsInvalidValuesAndOr() {
        XCTAssertEqual(labels(chips("-from:anna after:soon is:important has:pdf https://x.example in:").query), [])
        XCTAssertEqual(labels(chips("from:anna OR from:bob in:inbox OR in:archive to:mira").query), ["to:mira"])
        XCTAssertEqual(labels(chips("date:2026 on:2026-01-02").query), [], "date: and on: are not in the chip list")
    }

    /// `NOT` excludes like `-`, so what follows it gets no chip; as a word it changes nothing.
    func testNoChipForWhatNotExcludes() {
        XCTAssertEqual(labels(chips("NOT from:anna to:mira").query), ["to:mira"])
        XCTAssertEqual(labels(chips("budget NOT is:unread").query), [])
        XCTAssertEqual(labels(chips("from:anna NOT").query), ["from:anna"])
        XCTAssertEqual(labels(chips("not from:anna").query), ["from:anna"])
        let fixed: [SearchCorrection] = [SearchCorrection(typed: "invoce", used: "invoice")]
        XCTAssertEqual(labels(chips("NOT invoce", corrections: fixed).query), [])
    }

    /// A group in parentheses is one filter over several words: no chip for a part of it.
    func testNoChipForPartsOfAGroup() {
        XCTAssertEqual(labels(chips("from:(anna smith) to:mira").query), ["to:mira"])
        XCTAssertEqual(labels(chips("NOT (draft from:bob) to:mira").query), ["to:mira"])
        XCTAssertEqual(labels(chips("-(draft from:bob) to:mira").query), ["to:mira"])
        XCTAssertEqual(labels(chips("in:(old) (draft from:bob").query), ["in:(old)", "from:bob"])
    }

    /// Dates with the year last get a chip exactly when the core accepts them.
    func testDatesWithTheYearLast() {
        XCTAssertEqual(
            labels(chips("after:20.11.2023 before:11/20/2023").query), ["after:20.11.2023", "before:11/20/2023"])
        XCTAssertEqual(labels(chips("after:20/11/2023").query), ["after:20/11/2023"])
        for value in ["20/20/2023", "11.20.2023", "20-11-2023", "11/20.2023", "11/20/23"] {
            XCTAssertEqual(labels(chips("after:" + value).query), [], value)
        }
    }

    /// A chip knows its token and value as UTF-16 ranges (after non-ASCII text too).
    func testRangesAreUTF16() throws {
        let text: String = #"договор 🙂 from:"Anna P" is:unread"#
        let set: FilterChipSet = chips(text)
        let from: FilterChip = try XCTUnwrap(set.query.first)
        guard case .query(let op, let token, let value) = from.kind else {
            return XCTFail("expected a query chip")
        }
        let units: [UInt16] = Array(text.utf16)
        XCTAssertEqual(op, .from)
        XCTAssertEqual(String(decoding: units[token], as: UTF16.self), #"from:"Anna P""#)
        XCTAssertEqual(String(decoding: units[value], as: UTF16.self), "Anna P")
    }

    // MARK: Suggestions

    /// The right group is fixed: has, in, account (two or more accounts), after; each hides once its operator is typed.
    func testSuggestionsAndHideRules() {
        XCTAssertEqual(labels(chips("invoice").suggestions), ["has:attachment", "in:any folder", "account:all", "after:any time"])
        XCTAssertEqual(labels(chips("invoice", accounts: 1).suggestions), ["has:attachment", "in:any folder", "after:any time"])
        XCTAssertEqual(labels(chips("-has:attachment folder:x since:7d").suggestions), ["account:all"])
        for query in ["before:7d", "newer:7d", "older:2026", "newer_than:2d", "older_than:3m", "(after:7d OR x)", "(older_than:"] {
            XCTAssertEqual(labels(chips(query).suggestions), ["has:attachment", "in:any folder", "account:all"], query)
        }
        XCTAssertEqual(labels(chips("in: account:").suggestions), ["has:attachment", "after:any time"], "a bare operator hides its chip")
        XCTAssertEqual(labels(chips("on:2026 has:att in:a account:b", accounts: 3).suggestions), [])
    }

    // MARK: Corrections

    /// One correction chip per corrected word, in the order the words are typed, after the filter chips; a word no longer typed has none.
    func testCorrectionChips() {
        let corrections: [SearchCorrection] = [
            SearchCorrection(typed: "invoce", used: "invoice"), SearchCorrection(typed: "anual", used: "annual"),
            SearchCorrection(typed: "gone", used: "done"),
        ]
        let set: FilterChipSet = chips("anual from:anna invoce", corrections: corrections)
        XCTAssertEqual(labels(set.query), ["from:anna", "anual → annual", "invoce → invoice"])
        XCTAssertEqual(set.query[2].operatorLabel, "")
        guard case .correction(let typed, let used, let token) = set.query[2].kind else {
            return XCTFail("expected a correction chip")
        }
        XCTAssertEqual([typed, used], ["invoce", "invoice"])
        XCTAssertEqual(token, 16..<22)
    }

    /// A quoted or excluded copy of the word is not the corrected word.
    func testCorrectionNeedsThePlainWord() {
        let corrections: [SearchCorrection] = [SearchCorrection(typed: "invoce", used: "invoice")]
        XCTAssertEqual(labels(chips(#""invoce" -invoce subject:invoce"#, corrections: corrections).query), ["subject:invoce"])
    }

    // MARK: Edits

    /// The x deletes the operator token and one space next to it.
    func testRemovingAToken() {
        XCTAssertEqual(FilterChipEdits.removing(0..<9, from: "from:anna invoice"), SearchEdit(text: "invoice", caret: 0))
        XCTAssertEqual(FilterChipEdits.removing(8..<17, from: "invoice from:anna"), SearchEdit(text: "invoice", caret: 7))
        XCTAssertEqual(FilterChipEdits.removing(8..<17, from: "invoice from:anna x"), SearchEdit(text: "invoice x", caret: 8))
        XCTAssertEqual(FilterChipEdits.removing(0..<9, from: "from:anna"), SearchEdit(text: "", caret: 0))
    }

    /// Appending puts a space between the text and the operator; the caret goes to the end.
    func testAppending() {
        XCTAssertEqual(FilterChipEdits.appending("in:", to: "invoice"), SearchEdit(text: "invoice in:", caret: 11))
        XCTAssertEqual(FilterChipEdits.appending("in:", to: "invoice "), SearchEdit(text: "invoice in:", caret: 11))
        XCTAssertEqual(FilterChipEdits.appending("has:attachment", to: ""), SearchEdit(text: "has:attachment", caret: 14))
    }

    /// A correction's x quotes the typed word; its body puts the correction in.
    func testCorrectionEdits() {
        XCTAssertEqual(FilterChipEdits.replacing(10..<16, with: "\"invoce\"", in: "from:anna invoce x"), SearchEdit(text: "from:anna \"invoce\" x", caret: 18))
        XCTAssertEqual(FilterChipEdits.replacing(10..<16, with: "invoice", in: "from:anna invoce"), SearchEdit(text: "from:anna invoice", caret: 17))
    }

    /// A token with no space after it leaves the one before it, so its neighbours stay two words.
    func testRemovingATokenThatTouchesTheNext() {
        XCTAssertEqual(
            FilterChipEdits.removing(8..<19, from: #"invoice from:"anna"budget"#), SearchEdit(text: "invoice budget", caret: 8))
    }

    /// Clicking a chip selects the value for operators with a value list, the token otherwise.
    func testClickSelection() throws {
        let set: FilterChipSet = chips("from:anna subject:plan has:attachment after:7d")
        let selections: [Range<Int>?] = set.query.map(FilterChipEdits.selection(for:))
        XCTAssertEqual(selections, [5..<9, 10..<22, 23..<37, 44..<46])
    }

    /// Every operator decides whether a click opens a value list.
    func testEveryOperatorHasAClickRule() {
        for op in FilterOperator.allCases {
            _ = op.opensValueList
            XCTAssertFalse(op.name.isEmpty)
        }
        XCTAssertEqual(FilterOperator.allCases.filter(\.opensValueList), [
            .from, .to, .cc, .bcc, .inFolder, .label, .account, .after, .before, .newerThan, .olderThan, .larger, .smaller, .isFlag,
        ])
    }

    // MARK: Overflow

    /// Everything fits: all grey chips, no scrolling.
    func testEverythingFits() {
        let fit: FilterBarFit = FilterBarLayout.fit(available: 1176, queryWidths: [94, 130], suggestionWidths: [105, 87, 79, 95], sortWidth: 120)
        XCTAssertEqual(fit, FilterBarFit(suggestionCount: 4, scrollsQuery: false))
    }

    /// Grey chips drop from the end first.
    func testGreyChipsDropFromTheEnd() {
        // 94+6+130 = 230; +6+1+6 = 243; +105 = 348; +6+87 = 441; +12+120 = 573.
        let fit: FilterBarFit = FilterBarLayout.fit(available: 573, queryWidths: [94, 130], suggestionWidths: [105, 87, 79, 95], sortWidth: 120)
        XCTAssertEqual(fit, FilterBarFit(suggestionCount: 2, scrollsQuery: false))
        let none: FilterBarFit = FilterBarLayout.fit(available: 362, queryWidths: [94, 130], suggestionWidths: [105], sortWidth: 120)
        XCTAssertEqual(none, FilterBarFit(suggestionCount: 0, scrollsQuery: false))
    }

    /// When the query chips alone do not fit they scroll, with no grey chip left.
    func testQueryChipsScrollLast() {
        let fit: FilterBarFit = FilterBarLayout.fit(available: 361, queryWidths: [94, 130], suggestionWidths: [105], sortWidth: 120)
        XCTAssertEqual(fit, FilterBarFit(suggestionCount: 0, scrollsQuery: true))
        XCTAssertEqual(FilterBarLayout.scrollWidth(available: 588, sortWidth: 120), 458)
    }

    /// Without query chips the grey ones start at the left, with no divider.
    func testOnlyGreyChips() {
        let fit: FilterBarFit = FilterBarLayout.fit(available: 300, queryWidths: [], suggestionWidths: [105, 87, 79], sortWidth: 120)
        XCTAssertEqual(fit, FilterBarFit(suggestionCount: 1, scrollsQuery: false))
        XCTAssertFalse(FilterBarLayout.showsDivider(queryCount: 0, suggestionCount: 3))
        XCTAssertFalse(FilterBarLayout.showsDivider(queryCount: 2, suggestionCount: 0))
        XCTAssertTrue(FilterBarLayout.showsDivider(queryCount: 2, suggestionCount: 1))
    }
}
