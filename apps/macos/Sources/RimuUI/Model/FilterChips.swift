import Foundation
import RimuCore

/// One chip of the search filter bar.
public struct FilterChip: Equatable, Identifiable, Sendable {
    /// What the chip stands for.
    public enum Kind: Equatable, Sendable {
        /// An operator in the query (Active style): its whole token and its
        /// value, as UTF-16 ranges of the search text.
        case query(FilterOperator, token: Range<Int>, value: Range<Int>)
        /// A corrected word (Active style, no operator): the word's token.
        case correction(typed: String, used: String, token: Range<Int>)
        /// A filter to add (Neutral style, no x).
        case suggestion(FilterOperator)
    }

    /// What the chip stands for.
    public let kind: Kind
    /// The operator part ("from:"), empty for a correction.
    public let operatorLabel: String
    /// The value part ("anna", "invoce → invoice", "any folder").
    public let value: String

    /// Stable id within the bar.
    public var id: String {
        switch kind {
        case .query(_, let token, _):
            return "q\(token.lowerBound)"
        case .correction(_, _, let token):
            return "c\(token.lowerBound)"
        case .suggestion(let op):
            return "s" + op.name
        }
    }

    /// Whether it is drawn in the Active style (with an x).
    public var isActive: Bool {
        switch kind {
        case .query, .correction:
            return true
        case .suggestion:
            return false
        }
    }
}

/// The two groups of the bar: chips from the query (operators, then
/// corrected words) and the grey filters to add.
public struct FilterChipSet: Equatable, Sendable {
    /// The left group.
    public let query: [FilterChip]
    /// The right group, in its fixed order.
    public let suggestions: [FilterChip]
}

/// Derives the filter chips from the search text, always (spec items 1, 5, 6).
///
/// A chip stands for a term that holds for the whole query on its own, so
/// that changing or removing it touches nothing else. Parts of a group, of an
/// `OR` and of an exclusion get none and stay as typed.
public enum FilterChips {
    /// The right group's operators and values, in order.
    static let suggestionOrder: [(FilterOperator, String)] = [
        (.has, "attachment"), (.inFolder, "any folder"), (.account, "all"), (.after, "any time"),
    ]

    /// The chips for a search text.
    ///
    /// - Parameters:
    ///   - text: The search text.
    ///   - corrections: The words the core corrected for the shown results.
    ///   - accountCount: How many accounts the app has ("account: all" needs two).
    /// - Returns: The query chips (operators in order of appearance, then one
    ///   chip per corrected word still typed, in typing order) and the grey
    ///   chips whose operator is not in the text.
    public static func chips(text: String, corrections: [SearchCorrection], accountCount: Int) -> FilterChipSet {
        let terms: [SearchTerm] = SearchQueryReader.terms(in: text)
        let joined: Set<Int> = orNeighbours(terms)
        var query: [FilterChip] = []
        var present: Set<FilterOperator> = []
        var plainWords: [SearchTerm] = []
        for (index, term) in terms.enumerated() {
            if let name = term.operatorName, let op = FilterOperator.named(name) {
                present.insert(op)
            }
            guard term.place == .free, !term.negated, !term.isBare("OR") else {
                continue
            }
            guard let prefix = term.prefix else {
                if !term.quoted {
                    plainWords.append(term)
                }
                continue
            }
            guard !joined.contains(index), let op = FilterOperator.parsed(prefix: prefix, value: term.value) else {
                continue
            }
            let shown: String = op == .has ? "attachment" : term.value
            query.append(
                FilterChip(kind: .query(op, token: term.range, value: term.valueRange), operatorLabel: op.name + ":", value: shown))
        }
        query.append(contentsOf: correctionChips(corrections, words: plainWords))
        let suggestions: [FilterChip] = suggestionOrder.compactMap { op, value in
            let isTyped: Bool = op.limitsDate ? present.contains(where: \.limitsDate) : present.contains(op)
            guard !isTyped, op != .account || accountCount >= 2 else {
                return nil
            }
            return FilterChip(kind: .suggestion(op), operatorLabel: op.name + ":", value: value)
        }
        return FilterChipSet(query: query, suggestions: suggestions)
    }

    /// One chip per correction whose typed word is still a plain word of the
    /// text (each word used once), in the order the words are typed.
    ///
    /// - Parameters:
    ///   - corrections: The core's corrections.
    ///   - words: The plain words, in the order they are typed.
    /// - Returns: The chips.
    private static func correctionChips(_ corrections: [SearchCorrection], words: [SearchTerm]) -> [FilterChip] {
        var used: Set<Int> = []
        var found: [(position: Int, chip: FilterChip)] = []
        for correction in corrections {
            guard let word = words.first(where: { $0.value == correction.typed && !used.contains($0.range.lowerBound) }) else {
                continue
            }
            used.insert(word.range.lowerBound)
            let chip: FilterChip = FilterChip(
                kind: .correction(typed: correction.typed, used: correction.used, token: word.range),
                operatorLabel: "", value: "\(correction.typed) → \(correction.used)")
            found.append((word.range.lowerBound, chip))
        }
        return found.sorted { $0.position < $1.position }.map(\.chip)
    }

    /// The terms joined by `OR`: the ones just before and after each `OR`,
    /// and the last words to be found before it. The core drops an `OR`
    /// beside a filter, and what follows it then becomes an alternative to
    /// those (`from:anna in:work OR bob` finds Anna's mail or "bob").
    ///
    /// - Parameter terms: The terms.
    /// - Returns: Their indices.
    private static func orNeighbours(_ terms: [SearchTerm]) -> Set<Int> {
        var out: Set<Int> = []
        for (index, term) in terms.enumerated() where term.isOr {
            out.insert(index - 1)
            // An empty term (two quotes) is nothing to the core.
            let isEmpty: (SearchTerm) -> Bool = { $0.value.allSatisfy(\.isWhitespace) }
            out.formUnion(index + 1...(terms[(index + 1)...].firstIndex { !isEmpty($0) } ?? terms.count))
            if let words = terms[..<index].lastIndex(where: isFoundText) {
                out.insert(words)
            }
        }
        return out
    }

    /// Whether the core looks for a term in the text of the mail, on its own.
    ///
    /// - Parameter term: The term.
    /// - Returns: `false` for a filter, an exclusion and a part of a group.
    private static func isFoundText(_ term: SearchTerm) -> Bool {
        guard term.place == .free, !term.negated, !term.isBare("OR") else {
            return false
        }
        let op: FilterOperator? = term.prefix.flatMap { FilterOperator.parsed(prefix: $0, value: term.value) }
        return op?.takesGroup ?? true
    }
}
