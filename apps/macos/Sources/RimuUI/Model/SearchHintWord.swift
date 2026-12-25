import Foundation

/// A token of the search text cut for the hint panel: while a query is being
/// typed its groups are still open, so what belongs to the parentheses
/// around a word is told apart from the word itself.
struct SearchHintWord: Equatable {
    /// The whole token.
    let token: SearchToken
    /// The `-` and `(` before the word.
    let lead: String
    /// The operator with its colon, as typed (`in:`), and the parentheses of
    /// a group behind it (`from:(`). Empty for a word without an operator.
    let head: String
    /// The word or the value, with its quotes.
    let body: String
    /// The `)` that close groups after the word.
    let trail: String

    /// The lower-cased operator, if any.
    var operatorName: String? {
        head.firstIndex(of: ":").map { head[..<$0].lowercased() }
    }

    /// The UTF-16 offset in the search text right after the operator's colon
    /// (where the word starts when there is no operator).
    var operatorEnd: Int {
        token.start + (lead + head.prefix { $0 != "(" }).utf16.count
    }

    /// The UTF-16 offset in the search text where the word or the value starts.
    var valueStart: Int {
        token.start + (lead + head).utf16.count
    }

    /// Whether a `(` stands right before an empty place for a word.
    var opensGroup: Bool {
        head.isEmpty && body.isEmpty && lead.hasSuffix("(")
    }

    /// An empty word between others.
    ///
    /// - Parameter caret: Where it is, a UTF-16 offset.
    init(emptyAt caret: Int) {
        token = SearchToken(start: caret, end: caret, text: "")
        lead = ""
        head = ""
        body = ""
        trail = ""
    }

    /// Read the word that starts at a position.
    ///
    /// A quoted value ends with its closing quote (and the parentheses after
    /// it), any other with the next space. A `)` belongs to the value when
    /// its `(` does (`in:Work(old)`).
    ///
    /// - Parameters:
    ///   - text: The search text.
    ///   - start: Where the word starts; not a space.
    private init(in string: String, from start: String.Index) {
        let text: String.UnicodeScalarView = string.unicodeScalars
        let rest: Substring.UnicodeScalarView = text[start...]
        let leadEnd: String.Index = rest.firstIndex { $0 != "-" && $0 != "(" } ?? text.endIndex
        var valueStart: String.Index = leadEnd
        let colon: String.Index = text[leadEnd...].firstIndex { !SearchQueryReader.isNameScalar($0) } ?? text.endIndex
        if colon > leadEnd, colon < text.endIndex, text[colon] == ":" {
            valueStart = text.index(after: colon)
            if FilterOperator.named(String(text[leadEnd..<colon]).lowercased())?.takesGroup == true {
                valueStart = text[valueStart...].firstIndex { $0 != "(" } ?? text.endIndex
            }
        }
        let isQuoted: Bool = valueStart < text.endIndex && text[valueStart] == "\""
        let end: String.Index
        var valueEnd: String.Index
        if isQuoted {
            let close: String.Index? = text[text.index(after: valueStart)...].firstIndex(of: "\"")
            valueEnd = close.map { text.index(after: $0) } ?? text.endIndex
            end = text[valueEnd...].firstIndex { $0 != ")" } ?? text.endIndex
        } else {
            end = text[valueStart...].firstIndex(where: SearchQueryReader.isSpace) ?? text.endIndex
            valueEnd = end
            var surplus: Int = text[valueStart..<end].reduce(0) { $0 + ($1 == ")" ? 1 : $1 == "(" ? -1 : 0) }
            while surplus > 0, valueEnd > valueStart, text[text.index(before: valueEnd)] == ")" {
                valueEnd = text.index(before: valueEnd)
                surplus -= 1
            }
        }
        token = SearchToken(
            start: start.utf16Offset(in: string), end: end.utf16Offset(in: string), text: String(text[start..<end]))
        lead = String(text[start..<leadEnd])
        head = String(text[leadEnd..<valueStart])
        body = String(text[valueStart..<valueEnd])
        trail = String(text[valueEnd..<end])
    }

    /// Cut the search text into words.
    ///
    /// - Parameter text: The search text.
    /// - Returns: The words in order.
    static func words(in text: String) -> [SearchHintWord] {
        let scalars: String.UnicodeScalarView = text.unicodeScalars
        var words: [SearchHintWord] = []
        var index: String.Index = scalars.startIndex
        while let start = scalars[index...].firstIndex(where: { !SearchQueryReader.isSpace($0) }) {
            let word: SearchHintWord = SearchHintWord(in: text, from: start)
            words.append(word)
            index = text.utf16.index(text.utf16.startIndex, offsetBy: word.token.end)
        }
        return words
    }

    /// The part of the word or the value before the caret, without the
    /// opening quote.
    ///
    /// - Parameter caret: The caret, a UTF-16 offset of the search text.
    /// - Returns: The text.
    func typedValue(upTo caret: Int) -> String {
        let typed: String = Self.start(of: body, length: caret - valueStart)
        return typed.hasPrefix("\"") ? String(typed.dropFirst()) : typed
    }

    /// The part of the operator, or of a word without one, before the caret.
    ///
    /// - Parameter caret: The caret, a UTF-16 offset of the search text.
    /// - Returns: The text.
    func typedName(upTo caret: Int) -> String {
        Self.start(of: head + body, length: caret - token.start - lead.utf16.count)
    }

    /// The first part of a text.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - length: How many UTF-16 units; none when negative.
    /// - Returns: The part.
    private static func start(of text: String, length: Int) -> String {
        String(decoding: Array(text.utf16.prefix(max(0, length))), as: UTF16.self)
    }

    // MARK: Groups around a word

    /// A group that is open at a place in the text.
    private struct Frame {
        /// The operator before its parenthesis (`from:(`), if any.
        let operatorName: String?
        /// Whether it is excluded, with `-` or `NOT`, or is inside one that is.
        let isExcluded: Bool
    }

    /// The operator that the group around a place belongs to.
    ///
    /// - Parameters:
    ///   - position: The place, a UTF-16 offset where a word starts.
    ///   - words: The words of the search text.
    /// - Returns: The operator of the innermost open group that has one
    ///   (`from` in `from:(anna OR `), or `nil`.
    static func enclosingOperator(at position: Int, in words: [SearchHintWord]) -> String? {
        frames(after: words.prefix { $0.token.end <= position && $0.token.start < position }).last { $0.operatorName != nil }?.operatorName
    }

    /// The accounts a search text asks for, for the lists of folders.
    ///
    /// - Parameter text: The search text.
    /// - Returns: The values of its `account:` terms that are not excluded, lower-case.
    static func accounts(in text: String) -> [String] {
        let words: [SearchHintWord] = words(in: text)
        return words.indices.compactMap { index in
            let word: SearchHintWord = words[index]
            guard word.operatorName == "account" else {
                return nil
            }
            let isExcluded: Bool = word.lead.contains("-") || (index > 0 && words[index - 1].isNot)
                || frames(after: words[..<index]).contains(where: \.isExcluded)
            let value: String = word.body.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
            return isExcluded || value.isEmpty ? nil : value
        }
    }

    /// Whether this is the word `NOT`.
    private var isNot: Bool {
        token.text == "NOT"
    }

    /// The groups still open after some words.
    ///
    /// - Parameter words: The first words of the search text.
    /// - Returns: The groups, the outermost first.
    private static func frames(after words: ArraySlice<SearchHintWord>) -> [Frame] {
        var frames: [Frame] = []
        var afterNot: Bool = false
        for word in words {
            var isExcluded: Bool = afterNot || frames.last?.isExcluded == true
            for character in word.lead {
                if character == "-" {
                    isExcluded = true
                } else {
                    frames.append(Frame(operatorName: nil, isExcluded: isExcluded))
                }
            }
            for character in word.head where character == "(" {
                frames.append(Frame(operatorName: word.operatorName, isExcluded: isExcluded))
            }
            frames.removeLast(min(word.trail.count, frames.count))
            afterNot = word.isNot
        }
        return frames
    }
}
