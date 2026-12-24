import Foundation
import RimuCore

/// A search operator that gets a filter chip, under its canonical name
/// (aliases such as `f:`, `folder:` or `since:` map to these, as in the
/// core's query parser).
public enum FilterOperator: CaseIterable, Equatable, Sendable {
    /// `from:` (alias `f:`).
    case from
    /// `to:` (alias `t:`).
    case to
    /// `cc:`.
    case cc
    /// `subject:` (alias `s:`).
    case subject
    /// `body:`.
    case body
    /// `attachment:` (alias `att:`).
    case attachment
    /// `filename:` (alias `file:`).
    case filename
    /// `has:attachment`.
    case has
    /// `in:` (alias `folder:`).
    case inFolder
    /// `account:`.
    case account
    /// `after:` (alias `since:`).
    case after
    /// `before:` (alias `until:`).
    case before
    /// `is:`.
    case isFlag

    /// The canonical name, without the colon.
    public var name: String {
        switch self {
        case .from: return "from"
        case .to: return "to"
        case .cc: return "cc"
        case .subject: return "subject"
        case .body: return "body"
        case .attachment: return "attachment"
        case .filename: return "filename"
        case .has: return "has"
        case .inFolder: return "in"
        case .account: return "account"
        case .after: return "after"
        case .before: return "before"
        case .isFlag: return "is"
        }
    }

    /// Whether clicking its chip selects the value and opens the value list
    /// (people, dates, folders, accounts, flags); otherwise the click only
    /// selects the token (`has:attachment` and the free-text operators).
    public var opensValueList: Bool {
        switch self {
        case .from, .to, .cc, .inFolder, .account, .after, .before, .isFlag:
            return true
        case .subject, .body, .attachment, .filename, .has:
            return false
        }
    }

    /// Whether parentheses after it make a group (`from:(anna OR bob)`): the
    /// operators that search text. After the others they are part of the value.
    var takesGroup: Bool {
        switch self {
        case .from, .to, .cc, .subject, .body, .attachment, .filename:
            return true
        case .has, .inFolder, .account, .after, .before, .isFlag:
            return false
        }
    }

    /// The operator a typed (lower-case) prefix names, valid value or not.
    ///
    /// - Parameter prefix: The text before the colon, lower-cased.
    /// - Returns: The operator, or `nil`. `date:` and `on:` count as `after:`
    ///   here (they set it), so they hide the "after: any time" chip. The
    ///   prefix is arbitrary user text, so the last arm is a deliberate
    ///   fallback for an open domain.
    static func named(_ prefix: String) -> FilterOperator? {
        switch prefix {
        case "from", "f": return .from
        case "to", "t": return .to
        case "cc": return .cc
        case "subject", "s": return .subject
        case "body": return .body
        case "attachment", "att": return .attachment
        case "filename", "file": return .filename
        case "has": return .has
        case "in", "folder": return .inFolder
        case "account": return .account
        case "after", "since", "date", "on": return .after
        case "before", "until": return .before
        case "is": return .isFlag
        default: return nil
        }
    }

    /// The operator a typed prefix stands for when its value is valid, as the
    /// core parses it (an invalid value makes the token plain text).
    ///
    /// - Parameters:
    ///   - prefix: The text before the colon, lower-cased.
    ///   - value: The value, without quotes.
    /// - Returns: The operator, or `nil` when the token is no chip operator.
    static func parsed(prefix: String, value: String) -> FilterOperator? {
        let lower: String = value.lowercased()
        guard prefix != "date", prefix != "on", let op = named(prefix), !value.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        switch op {
        case .from, .to, .cc, .subject, .body, .attachment, .filename, .inFolder, .account:
            return op
        case .has:
            return ["attachment", "attachments", "att"].contains(lower) ? op : nil
        case .after, .before:
            return FilterChips.isDate(lower) ? op : nil
        case .isFlag:
            return ["unread", "read", "starred", "flagged"].contains(lower) ? op : nil
        }
    }
}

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
        let tokens: [SearchToken] = SearchHints.tokens(in: text)
        let joined: Set<Int> = orNeighbours(tokens)
        let excluded: Set<Int> = notPairs(tokens)
        let grouped: Set<Int> = groupMembers(tokens, excluded: excluded)
        var query: [FilterChip] = []
        var present: Set<FilterOperator> = []
        var plainWords: [(index: Int, token: SearchToken)] = []
        for (index, token) in tokens.enumerated() {
            let parts: TokenParts = TokenParts(token)
            if let name = parts.prefix ?? parts.bareOperator, let op = FilterOperator.named(name) {
                present.insert(op)
            }
            guard !excluded.contains(index), !grouped.contains(index) else {
                continue
            }
            if parts.prefix == nil, !parts.negated, !parts.quoted, token.text != "OR" {
                plainWords.append((index, token))
            }
            guard !parts.negated, !joined.contains(index), let prefix = parts.prefix,
                let op = FilterOperator.parsed(prefix: prefix, value: parts.value)
            else {
                continue
            }
            let shown: String = op == .has ? "attachment" : parts.value
            query.append(FilterChip(kind: .query(op, token: token.start..<token.end, value: parts.valueRange), operatorLabel: op.name + ":", value: shown))
        }
        query.append(contentsOf: correctionChips(corrections, words: plainWords))
        let suggestions: [FilterChip] = suggestionOrder.compactMap { op, value in
            guard !present.contains(op), op != .account || accountCount >= 2 else {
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
    ///   - words: The plain-word tokens with their positions.
    /// - Returns: The chips.
    private static func correctionChips(_ corrections: [SearchCorrection], words: [(index: Int, token: SearchToken)]) -> [FilterChip] {
        var used: Set<Int> = []
        var found: [(Int, FilterChip)] = []
        for correction in corrections {
            guard let word = words.first(where: { $0.token.text == correction.typed && !used.contains($0.index) }) else {
                continue
            }
            used.insert(word.index)
            let chip: FilterChip = FilterChip(
                kind: .correction(typed: correction.typed, used: correction.used, token: word.token.start..<word.token.end),
                operatorLabel: "", value: "\(correction.typed) → \(correction.used)")
            found.append((word.index, chip))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The tokens joined by `OR`: the ones just before and after each `OR`.
    ///
    /// - Parameter tokens: The tokens.
    /// - Returns: Their indices.
    private static func orNeighbours(_ tokens: [SearchToken]) -> Set<Int> {
        var out: Set<Int> = []
        for (index, token) in tokens.enumerated() where token.text == "OR" {
            out.insert(index - 1)
            out.insert(index + 1)
        }
        return out
    }

    /// Every `NOT` that excludes the token after it, and that token. A `NOT`
    /// at the end or before an `OR` is a word, as in the core.
    ///
    /// - Parameter tokens: The tokens.
    /// - Returns: Their indices.
    private static func notPairs(_ tokens: [SearchToken]) -> Set<Int> {
        var out: Set<Int> = []
        for (index, token) in tokens.enumerated() where token.text == "NOT" && !out.contains(index) {
            guard index + 1 < tokens.count, tokens[index + 1].text != "OR" else {
                continue
            }
            out.formUnion([index, index + 1])
        }
        return out
    }

    /// The tokens of groups in parentheses: `from:(anna OR bob)`,
    /// `-(draft OR plan)` and `NOT (draft OR plan)`. Such a group is one
    /// filter written over several tokens, so none of them stands for itself.
    ///
    /// - Parameters:
    ///   - tokens: The tokens.
    ///   - excluded: Each `NOT` with the token after it.
    /// - Returns: Their indices.
    private static func groupMembers(_ tokens: [SearchToken], excluded: Set<Int>) -> Set<Int> {
        var out: Set<Int> = []
        for (index, token) in tokens.enumerated() where !out.contains(index) {
            let parts: TokenParts = TokenParts(token)
            let opens: Bool
            if let prefix = parts.prefix {
                opens = FilterOperator.named(prefix)?.takesGroup ?? false
            } else {
                opens = parts.negated || excluded.contains(index)
            }
            guard opens, !parts.quoted, parts.value.hasPrefix("("),
                let last = tokens[index...].firstIndex(where: { $0.text.hasSuffix(")") })
            else {
                continue
            }
            out.formUnion(index...last)
        }
        return out
    }

    /// Whether a date operator's value is valid, as the core reads it:
    /// `today`, `yesterday`, `Nd`, `YYYY`, `YYYY-MM` or `YYYY-MM-DD` (also
    /// with `/` or `.`), or with the year last `D.M.YYYY`, `M/D/YYYY` and,
    /// when the first number can only be the day, `D/M/YYYY`.
    ///
    /// - Parameter value: The value, lower-cased.
    /// - Returns: `true` when the core accepts it.
    static func isDate(_ value: String) -> Bool {
        if value == "today" || value == "yesterday" {
            return true
        }
        if value.hasSuffix("d"), let days = Int(value.dropLast()), (0...36_500).contains(days) {
            return true
        }
        let parts: [Substring] = value.split(omittingEmptySubsequences: false, whereSeparator: { "-/.".contains($0) })
        if parts.count == 3, parts[2].count == 4, Int(parts[2]) != nil, let first = Int(parts[0]), let second = Int(parts[1]) {
            let separators: String = value.filter { "-/.".contains($0) }
            let dayFirst: Bool = separators == ".." || (separators == "//" && first > 12)
            guard dayFirst || separators == "//" else {
                return false
            }
            let (day, month): (Int, Int) = dayFirst ? (first, second) : (second, first)
            return (1...12).contains(month) && (1...31).contains(day)
        }
        guard let year = parts.first, year.count == 4, Int(year) != nil, parts.count <= 3 else {
            return false
        }
        if parts.count >= 2 {
            guard let month = Int(parts[1]), (1...12).contains(month) else {
                return false
            }
        }
        if parts.count == 3 {
            guard let day = Int(parts[2]), (1...31).contains(day) else {
                return false
            }
        }
        return true
    }
}

/// A token split as the core's tokenizer reads it: a leading `-`, an
/// optional `prefix:` and the value (quotes removed).
struct TokenParts {
    /// Preceded by `-`.
    let negated: Bool
    /// The lower-cased operator before the colon, if any.
    let prefix: String?
    /// The value, without quotes.
    let value: String
    /// The value was double-quoted.
    let quoted: Bool
    /// The value's UTF-16 range in the search text (inside the quotes).
    let valueRange: Range<Int>
    /// For an operator with nothing after its colon yet ("in:"), its
    /// lower-cased name; the core reads such a token as a word.
    let bareOperator: String?

    /// Split a token.
    ///
    /// - Parameter token: The token.
    init(_ token: SearchToken) {
        let units: [UInt16] = Array(token.text.utf16)
        var index: Int = 0
        negated = units.count > 1 && units[0] == 0x2D
        if negated {
            index = 1
        }
        var end: Int = index
        while end < units.count, Self.isWordUnit(units[end]) {
            end += 1
        }
        let name: String = String(decoding: units[index..<end], as: UTF16.self).lowercased()
        if end > index, end + 1 < units.count, units[end] == 0x3A {
            prefix = name
            bareOperator = nil
            index = end + 1
        } else {
            prefix = nil
            bareOperator = end > index && end + 1 == units.count && units[end] == 0x3A ? name : nil
        }
        quoted = index < units.count && units[index] == 0x22
        var valueStart: Int = index
        var valueEnd: Int = units.count
        if quoted {
            valueStart = index + 1
            valueEnd = units[valueStart...].firstIndex(of: 0x22) ?? units.count
        }
        value = String(decoding: units[min(valueStart, valueEnd)..<valueEnd], as: UTF16.self)
        valueRange = (token.start + valueStart)..<(token.start + max(valueStart, valueEnd))
    }

    /// Whether a UTF-16 unit may be part of an operator name (letters, digits, `_`).
    ///
    /// - Parameter unit: The unit.
    /// - Returns: `true` for an operator name character.
    private static func isWordUnit(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else {
            return false
        }
        return scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }
}
