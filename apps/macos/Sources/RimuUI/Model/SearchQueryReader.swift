import Foundation

/// A term of the search text as the core's lexer reads it
/// (`crates/rimu-search/src/lexer.rs`), with where it stands in the query.
struct SearchTerm: Equatable {
    /// What the parts of a query around a term make of it.
    enum Place: Equatable {
        /// On its own: it holds for the whole query.
        case free
        /// A `NOT` that excludes what follows, or the term it excludes.
        case excluded
        /// Inside parentheses, or part of ones that make no group (yet): its
        /// meaning depends on the terms beside it.
        case group
    }

    /// The whole term as UTF-16 offsets of the search text, with its `-` and operator.
    let range: Range<Int>
    /// Preceded by `-`.
    let negated: Bool
    /// The lower-cased operator before the colon, if any.
    let prefix: String?
    /// The value, without quotes.
    let value: String
    /// The value's UTF-16 range in the search text (inside the quotes).
    let valueRange: Range<Int>
    /// The value was double-quoted.
    let quoted: Bool
    /// Where it stands.
    let place: Place

    /// Whether this is the bare upper-case word `word` (`OR`, `NOT`).
    ///
    /// - Parameter word: The word.
    /// - Returns: `true` for that word without quotes, operator or `-`.
    func isBare(_ word: String) -> Bool {
        prefix == nil && !quoted && !negated && value == word
    }

    /// Whether the core reads the `OR` between two alternatives: also in
    /// `NOT -OR`, where the two signs cancel out.
    var isOr: Bool {
        isBare("OR") || (place == .excluded && negated && prefix == nil && !quoted && value == "OR")
    }

    /// The lower-cased name of the operator the term is written with, also
    /// where the core reads a word because the value is missing (`in:`) or
    /// the parenthesis before it is still open (`(in:work`).
    var operatorName: String? {
        if let prefix {
            return prefix
        }
        let written: Substring = value.drop { $0 == "(" || $0 == "-" }
        guard !quoted, let colon = written.firstIndex(of: ":"), colon > written.startIndex else {
            return nil
        }
        let name: Substring = written[..<colon]
        return name.unicodeScalars.allSatisfy(SearchQueryReader.isNameScalar) ? name.lowercased() : nil
    }
}

/// Reads the search text the way the core's lexer does: quotes, `-` and
/// `NOT`, and groups in parentheses (`crates/rimu-search/README.md`, "Query
/// syntax"). Pure.
struct SearchQueryReader {
    /// Most groups inside each other, as in the core; the parentheses of a
    /// deeper one are punctuation.
    private static let maxDepth: Int = 20

    /// Where a sequence of terms is read.
    private struct Level {
        /// How many groups are around it.
        let depth: Int
        /// It is behind an operator (`from:(…)`), where another operator has no meaning.
        let wordsOnly: Bool
    }

    /// What stands where a group may be.
    private enum Group {
        /// No group is written here.
        case none
        /// Something in parentheses that is no group.
        case unreadable
        /// The terms inside, and the position after the group.
        case read([SearchTerm], end: Int)
    }

    /// The text as Unicode scalars, the units the core counts in.
    private let scalars: [Unicode.Scalar]
    /// The UTF-16 offset of every scalar, and of the text's end.
    private let offsets: [Int]

    /// Read a search text.
    ///
    /// - Parameter text: The text.
    /// - Returns: Its terms in order, every `OR` and those inside groups included.
    static func terms(in text: String) -> [SearchTerm] {
        let reader: SearchQueryReader = SearchQueryReader(text)
        return reader.sequence(from: 0, to: reader.scalars.count, level: Level(depth: 0, wordsOnly: false)) ?? []
    }

    /// Prepare a text for reading.
    ///
    /// - Parameter text: The text.
    private init(_ text: String) {
        let scalars: [Unicode.Scalar] = Array(text.unicodeScalars)
        var offsets: [Int] = [0]
        offsets.reserveCapacity(scalars.count + 1)
        for scalar in scalars {
            offsets.append(offsets[offsets.count - 1] + (scalar.value > 0xFFFF ? 2 : 1))
        }
        self.scalars = scalars
        self.offsets = offsets
    }

    /// Read the terms of a stretch of the text.
    ///
    /// - Parameters:
    ///   - start: Where it starts.
    ///   - limit: Where it ends (exclusive).
    ///   - level: Its place among the groups.
    /// - Returns: The terms, or `nil` when only words may stand there and
    ///   something else does.
    private func sequence(from start: Int, to limit: Int, level: Level) -> [SearchTerm]? {
        let place: SearchTerm.Place = level.depth == 0 ? .free : .group
        var terms: [SearchTerm] = []
        var index: Int = start
        // The end of parentheses that make no group.
        var brokenEnd: Int = start
        while let position = nextTerm(from: index, to: limit) {
            let here: SearchTerm.Place = position < brokenEnd ? .group : place
            let (word, wordEnd): (SearchTerm, Int) = word(at: position, to: limit, place: here)
            if word.isBare("NOT") {
                if let (negated, end) = excluded(from: wordEnd, to: limit, level: level) {
                    terms.append(word.placed(here == .free ? .excluded : here))
                    terms.append(contentsOf: negated.map { here == .free ? $0 : $0.placed(here) })
                    index = end
                    continue
                }
                // Before parentheses that make no group it is a word; without
                // the term that starts them it would exclude the one after.
                brokenEnd = max(brokenEnd, (nextTerm(from: wordEnd, to: limit) ?? wordEnd) + 1)
            }
            switch group(at: position, to: limit, level: level) {
            case .read(let inside, let end):
                terms.append(contentsOf: inside)
                index = end
            case .unreadable where level.wordsOnly:
                return nil
            case .unreadable:
                let end: Int? = brokenGroupEnd(from: head(at: position, to: limit).value, to: limit)
                brokenEnd = max(brokenEnd, end ?? brokenEnd)
                terms.append(end == nil ? word : word.placed(.group))
                index = wordEnd
            case .none:
                terms.append(word)
                index = wordEnd
            }
        }
        guard !level.wordsOnly || terms.allSatisfy({ $0.prefix == nil }) else {
            return nil
        }
        return terms
    }

    /// Read what a `NOT` excludes.
    ///
    /// - Parameters:
    ///   - start: The position after the `NOT`.
    ///   - limit: Where the stretch ends.
    ///   - level: Its place among the groups.
    /// - Returns: The excluded terms and the position after them; `nil` when
    ///   the `NOT` is a word (nothing follows, an `OR` does, or a group that
    ///   cannot be read).
    private func excluded(from start: Int, to limit: Int, level: Level) -> ([SearchTerm], Int)? {
        guard let position = nextTerm(from: start, to: limit) else {
            return nil
        }
        switch group(at: position, to: limit, level: level) {
        case .read(let inside, let end):
            return (inside, end)
        case .unreadable:
            return nil
        case .none:
            let (word, end): (SearchTerm, Int) = word(at: position, to: limit, place: level.depth == 0 ? .excluded : .group)
            return word.isBare("OR") ? nil : ([word], end)
        }
    }

    /// Read a group, `(…)` or `from:(…)`, closed by a parenthesis at the end of a word.
    ///
    /// - Parameters:
    ///   - position: Where it would start; not a space.
    ///   - limit: Where the stretch ends.
    ///   - level: Its place among the groups.
    /// - Returns: The group, if there is one.
    private func group(at position: Int, to limit: Int, level: Level) -> Group {
        let (_, prefix, open): (Bool, String?, Int) = head(at: position, to: limit)
        let takesGroup: Bool = prefix.map { FilterOperator.named($0)?.takesGroup ?? false } ?? true
        guard scalars[open] == "(", takesGroup else {
            return .none
        }
        guard level.depth < Self.maxDepth, !(level.wordsOnly && prefix != nil),
            let close = closingParenthesis(of: open, to: limit),
            close + 1 == limit || Self.isSpace(scalars[close + 1]),
            isWhole(from: open + 1, to: close)
        else {
            return .unreadable
        }
        let inside: Level = Level(depth: level.depth + 1, wordsOnly: level.wordsOnly || prefix != nil)
        guard let terms = sequence(from: open + 1, to: close, level: inside) else {
            return .unreadable
        }
        return .read(terms, end: close + 1)
    }

    /// Read one term: up to the closing quote for a quoted value, else to the next space.
    ///
    /// - Parameters:
    ///   - position: Where it starts; not a space.
    ///   - limit: Where the stretch ends.
    ///   - place: Where the term stands.
    /// - Returns: The term and the position after it.
    private func word(at position: Int, to limit: Int, place: SearchTerm.Place) -> (SearchTerm, Int) {
        let (negated, prefix, start): (Bool, String?, Int) = head(at: position, to: limit)
        let quoted: Bool = scalars[start] == "\""
        let value: Range<Int>
        let end: Int
        if quoted {
            let close: Int = scalars[(start + 1)..<limit].firstIndex(of: "\"") ?? limit
            value = (start + 1)..<close
            end = min(close + 1, limit)
        } else {
            end = scalars[start..<limit].firstIndex(where: Self.isSpace) ?? limit
            value = start..<end
        }
        let term: SearchTerm = SearchTerm(
            range: offsets[position]..<offsets[end], negated: negated, prefix: prefix, value: string(value),
            valueRange: offsets[value.lowerBound]..<offsets[value.upperBound], quoted: quoted, place: place)
        return (term, end)
    }

    /// Read an optional `-` and an optional `operator:`.
    ///
    /// - Parameters:
    ///   - position: Where the term starts; not a space.
    ///   - limit: Where the stretch ends.
    /// - Returns: Whether there is a `-`, the lower-cased operator and the
    ///   position of the value, which is not empty.
    private func head(at position: Int, to limit: Int) -> (negated: Bool, prefix: String?, value: Int) {
        let negated: Bool = scalars[position] == "-" && position + 1 < limit && !Self.isSpace(scalars[position + 1])
        let start: Int = negated ? position + 1 : position
        let colon: Int = scalars[start..<limit].firstIndex { !Self.isNameScalar($0) } ?? limit
        guard colon > start, colon + 1 < limit, scalars[colon] == ":", !Self.isSpace(scalars[colon + 1]) else {
            return (negated, nil, start)
        }
        return (negated, string(start..<colon).lowercased(), colon + 1)
    }

    /// Where parentheses that make no group end.
    ///
    /// A change between them could turn them into a group, so the terms there
    /// do not stand for themselves. When the closing one cannot be told (a
    /// quote is open), that is everything up to the end.
    ///
    /// - Parameters:
    ///   - open: The opening parenthesis.
    ///   - limit: Where the stretch ends.
    /// - Returns: The position after them, or `nil` when nothing closes them yet.
    private func brokenGroupEnd(from open: Int, to limit: Int) -> Int? {
        guard scalars[open..<limit].contains(")") else {
            return nil
        }
        return closingParenthesis(of: open, to: limit).map { $0 + 1 } ?? limit
    }

    /// The parenthesis that closes another; one inside quotes is text.
    ///
    /// - Parameters:
    ///   - open: The opening parenthesis.
    ///   - limit: Where the stretch ends.
    /// - Returns: Its position, or `nil` when it is missing.
    private func closingParenthesis(of open: Int, to limit: Int) -> Int? {
        var quoted: Bool = false
        var depth: Int = 0
        for index in open..<limit {
            let scalar: Unicode.Scalar = scalars[index]
            if scalar == "\"" {
                quoted.toggle()
            } else if scalar == "(", !quoted {
                depth += 1
            } else if scalar == ")", !quoted {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
        }
        return nil
    }

    /// Whether the inside of a group has something in it and no `OR` at either end.
    ///
    /// - Parameters:
    ///   - start: The position after the opening parenthesis.
    ///   - limit: The closing parenthesis.
    /// - Returns: `false` for a group that is not finished.
    private func isWhole(from start: Int, to limit: Int) -> Bool {
        let words: [ArraySlice<Unicode.Scalar>] = scalars[start..<limit].split(whereSeparator: Self.isSpace)
        guard let first = words.first, let last = words.last else {
            return false
        }
        let or: [Unicode.Scalar] = ["O", "R"]
        return !first.elementsEqual(or) && !last.elementsEqual(or)
    }

    /// The first position that is not a space.
    ///
    /// - Parameters:
    ///   - start: Where to look from.
    ///   - limit: Where the stretch ends.
    /// - Returns: The position, or `nil` when there is none.
    private func nextTerm(from start: Int, to limit: Int) -> Int? {
        (start..<max(start, limit)).first { !Self.isSpace(scalars[$0]) }
    }

    /// The text of some scalars.
    ///
    /// - Parameter range: Their positions.
    /// - Returns: The text.
    private func string(_ range: Range<Int>) -> String {
        var view: String.UnicodeScalarView = String.UnicodeScalarView()
        view.append(contentsOf: scalars[range])
        return String(view)
    }

    /// Whether a scalar separates terms.
    ///
    /// - Parameter scalar: The scalar.
    /// - Returns: `true` for white space.
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace
    }

    /// Whether a scalar may be part of an operator's name: letters, digits and `_`.
    ///
    /// - Parameter scalar: The scalar.
    /// - Returns: `true` when it may.
    static func isNameScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "_" || scalar.properties.isAlphabetic {
            return true
        }
        let category: Unicode.GeneralCategory = scalar.properties.generalCategory
        return category == .decimalNumber || category == .letterNumber || category == .otherNumber
    }
}

extension SearchTerm {
    /// The same term in another place.
    ///
    /// - Parameter place: The place.
    /// - Returns: The term.
    fileprivate func placed(_ place: Place) -> SearchTerm {
        SearchTerm(
            range: range, negated: negated, prefix: prefix, value: value, valueRange: valueRange, quoted: quoted, place: place)
    }
}
