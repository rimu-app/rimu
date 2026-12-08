import Foundation

/// A formatting action of the compose toolbar.
public enum MarkdownFormat: String, CaseIterable, Sendable {
    /// Bold text, written with `**`.
    case bold
    /// Italic text, written with `*`.
    case italic
    /// Struck-through text, written with `~~`.
    case strikethrough
    /// Inline code, written with a single backtick.
    case code
    /// A level 2 heading line, written with `## `.
    case heading
    /// A quoted line, written with `> `.
    case quote
    /// A bulleted list line, written with `- `.
    case bulletedList
    /// A numbered list line, written with `1. `, `2. ` and so on.
    case numberedList
    /// A link, written as `[text](url)`.
    case link
    /// A three-column table with two empty rows.
    case table
}

/// The result of a formatting action: the new text and the new selection.
public struct MarkdownEdit: Equatable, Sendable {
    /// The Markdown source after the action.
    public let text: String
    /// The selection after the action, as a UTF-16 range in `text` (NSRange semantics).
    public let selection: NSRange

    /// Creates an edit.
    ///
    /// - Parameters:
    ///   - text: The Markdown source after the action.
    ///   - selection: The selection after the action, as a UTF-16 range in `text`.
    public init(text: String, selection: NSRange) {
        self.text = text
        self.selection = selection
    }
}

/// Pure Markdown editing for the compose toolbar: wraps selections in inline
/// markers, toggles line prefixes, and inserts links and tables. All offsets
/// are UTF-16 offsets, so a surrogate pair is never split.
public enum MarkdownFormatting {
    /// Applies a formatting action to Markdown source.
    ///
    /// An out-of-bounds selection is clamped to the text, and a selection edge
    /// inside a surrogate pair moves to the pair's edge.
    ///
    /// - Parameters:
    ///   - format: The action to apply.
    ///   - text: The Markdown source.
    ///   - selection: The selection as a UTF-16 range into `text`; a length of 0 is a caret.
    /// - Returns: The new text and the new selection.
    public static func apply(_ format: MarkdownFormat, to text: String, selection: NSRange) -> MarkdownEdit {
        let units: [UInt16] = Array(text.utf16)
        let range: NSRange = clamp(selection, in: units)
        switch format {
        case .bold:
            return applyInline(InlineMarker.bold, to: units, range: range)
        case .italic:
            return applyInline(InlineMarker.italic, to: units, range: range)
        case .strikethrough:
            return applyInline(InlineMarker.strikethrough, to: units, range: range)
        case .code:
            return applyInline(InlineMarker.code, to: units, range: range)
        case .heading:
            return applyLines(.heading, to: units, range: range)
        case .quote:
            return applyLines(.quote, to: units, range: range)
        case .bulletedList:
            return applyLines(.bulletedList, to: units, range: range)
        case .numberedList:
            return applyLines(.numberedList, to: units, range: range)
        case .link:
            return applyLink(to: units, range: range)
        case .table:
            return applyTable(to: units, range: range)
        }
    }

    // MARK: - Character codes

    /// The code unit of `*`.
    private static let starUnit: UInt16 = 42
    /// The code unit of a line feed.
    private static let newlineUnit: UInt16 = 10
    /// The code unit of a carriage return.
    private static let returnUnit: UInt16 = 13
    /// The code unit of a space.
    private static let spaceUnit: UInt16 = 32
    /// The code unit of a tab.
    private static let tabUnit: UInt16 = 9
    /// The code unit of `>`.
    private static let quoteUnit: UInt16 = 62
    /// The code unit of `#`.
    private static let hashUnit: UInt16 = 35

    // MARK: - Shared helpers

    /// Converts UTF-16 code units to a string.
    ///
    /// - Parameter units: The code units.
    /// - Returns: The string they encode.
    private static func string(_ units: [UInt16]) -> String {
        return String(decoding: units, as: UTF16.self)
    }

    /// Converts a string to UTF-16 code units.
    ///
    /// - Parameter text: The string.
    /// - Returns: Its code units.
    private static func units(_ text: String) -> [UInt16] {
        return Array(text.utf16)
    }

    /// Builds an edit from code units and a selection.
    ///
    /// - Parameters:
    ///   - units: The new text as code units.
    ///   - location: The start of the new selection.
    ///   - length: The length of the new selection.
    /// - Returns: The edit.
    private static func edit(_ units: [UInt16], _ location: Int, _ length: Int) -> MarkdownEdit {
        return MarkdownEdit(text: string(units), selection: NSRange(location: location, length: length))
    }

    /// Tells whether a code unit is a space, tab or line break.
    ///
    /// - Parameter unit: The code unit.
    /// - Returns: `true` for whitespace.
    private static func isWhitespace(_ unit: UInt16) -> Bool {
        return unit == spaceUnit || unit == tabUnit || unit == newlineUnit || unit == returnUnit
    }

    /// Tells whether a code unit is a space or tab.
    ///
    /// - Parameter unit: The code unit.
    /// - Returns: `true` for a space or tab.
    private static func isBlankUnit(_ unit: UInt16) -> Bool {
        return unit == spaceUnit || unit == tabUnit
    }

    /// Tells whether a code unit is a high surrogate.
    ///
    /// - Parameter unit: The code unit.
    /// - Returns: `true` for a high surrogate.
    private static func isHighSurrogate(_ unit: UInt16) -> Bool {
        return unit >= 0xD800 && unit <= 0xDBFF
    }

    /// Tells whether a code unit is a low surrogate.
    ///
    /// - Parameter unit: The code unit.
    /// - Returns: `true` for a low surrogate.
    private static func isLowSurrogate(_ unit: UInt16) -> Bool {
        return unit >= 0xDC00 && unit <= 0xDFFF
    }

    /// Clamps a selection to the text and moves its edges out of surrogate pairs.
    ///
    /// - Parameters:
    ///   - selection: The requested selection.
    ///   - units: The text as code units.
    /// - Returns: A valid selection inside the text.
    private static func clamp(_ selection: NSRange, in units: [UInt16]) -> NSRange {
        let count: Int = units.count
        var start: Int = selection.location == NSNotFound ? count : min(max(selection.location, 0), count)
        let length: Int = max(selection.length, 0)
        var end: Int = length > count - start ? count : start + length
        if start > 0 && start < count && isLowSurrogate(units[start]) && isHighSurrogate(units[start - 1]) {
            start -= 1
        }
        if end > 0 && end < count && isLowSurrogate(units[end]) && isHighSurrogate(units[end - 1]) {
            end += 1
        }
        return NSRange(location: start, length: end - start)
    }

    /// Finds the start of the line that holds a position.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - index: A position in the text.
    /// - Returns: The offset just after the last line feed before `index`, or 0.
    private static func lineStart(_ units: [UInt16], at index: Int) -> Int {
        var position: Int = index
        while position > 0 && units[position - 1] != newlineUnit {
            position -= 1
        }
        return position
    }

    /// Finds the end of the line that holds a position.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - index: A position in the text.
    /// - Returns: The offset of the next line feed at or after `index`, or the text length.
    private static func lineEnd(_ units: [UInt16], at index: Int) -> Int {
        var position: Int = index
        while position < units.count && units[position] != newlineUnit {
            position += 1
        }
        return position
    }

    // MARK: - Inline formats

    /// An inline marker such as `**`.
    private struct InlineMarker {
        /// The marker's code units.
        let units: [UInt16]
        /// Whether the marker is made of `*`, whose runs need disambiguation.
        let isStar: Bool

        /// The bold marker `**`.
        static let bold: InlineMarker = InlineMarker(units: Array("**".utf16), isStar: true)
        /// The italic marker `*`.
        static let italic: InlineMarker = InlineMarker(units: Array("*".utf16), isStar: true)
        /// The strikethrough marker `~~`.
        static let strikethrough: InlineMarker = InlineMarker(units: Array("~~".utf16), isStar: false)
        /// The code marker, a single backtick.
        static let code: InlineMarker = InlineMarker(units: Array("`".utf16), isStar: false)

        /// The marker's length in code units.
        var count: Int { return units.count }

        /// Tells whether a marker run of the given length counts as this marker.
        ///
        /// A run of `*` is bold when it has 2 or at least 3 stars and italic
        /// when it has 1 or at least 3 stars; other markers need an exact match.
        ///
        /// - Parameter run: The length of the run next to the text.
        /// - Returns: `true` when the run carries this marker.
        func qualifies(_ run: Int) -> Bool {
            if isStar {
                if count == 2 {
                    return run == 2 || run >= 3
                }
                return run == 1 || run >= 3
            }
            return run == count
        }
    }

    /// Tells whether the marker's code units occur at a position.
    ///
    /// - Parameters:
    ///   - marker: The marker.
    ///   - units: The text as code units.
    ///   - index: The position to test.
    /// - Returns: `true` when the marker is there.
    private static func hasMarker(_ marker: InlineMarker, in units: [UInt16], at index: Int) -> Bool {
        if index < 0 || index + marker.count > units.count {
            return false
        }
        for offset in 0..<marker.count where units[index + offset] != marker.units[offset] {
            return false
        }
        return true
    }

    /// Measures the marker runs touching a range on both sides.
    ///
    /// - Parameters:
    ///   - marker: The marker.
    ///   - units: The text as code units.
    ///   - start: The start of the range.
    ///   - end: The end of the range.
    /// - Returns: The run length before `start` and after `end`; for markers
    ///   other than stars, the marker length when present and 0 otherwise.
    private static func adjacentRuns(_ marker: InlineMarker, in units: [UInt16], start: Int, end: Int) -> (left: Int, right: Int) {
        if marker.isStar {
            var left: Int = 0
            var index: Int = start
            while index > 0 && units[index - 1] == starUnit {
                left += 1
                index -= 1
            }
            var right: Int = 0
            index = end
            while index < units.count && units[index] == starUnit {
                right += 1
                index += 1
            }
            return (left, right)
        }
        let left: Int = hasMarker(marker, in: units, at: start - marker.count) ? marker.count : 0
        let right: Int = hasMarker(marker, in: units, at: end) ? marker.count : 0
        return (left, right)
    }

    /// Applies an inline marker to a selection or caret.
    ///
    /// - Parameters:
    ///   - marker: The marker to toggle.
    ///   - units: The text as code units.
    ///   - range: The clamped selection.
    /// - Returns: The edit.
    private static func applyInline(_ marker: InlineMarker, to units: [UInt16], range: NSRange) -> MarkdownEdit {
        if range.length == 0 {
            return applyInlineAtCaret(marker, to: units, caret: range.location)
        }
        let count: Int = marker.count
        var start: Int = range.location
        var end: Int = NSMaxRange(range)
        let original: (start: Int, end: Int) = (start, end)
        while start < end && isWhitespace(units[start]) {
            start += 1
        }
        while end > start && isWhitespace(units[end - 1]) {
            end -= 1
        }
        if start == end {
            // Only whitespace is selected: wrap it as it is.
            start = original.start
            end = original.end
        } else {
            // Markers just outside the selection.
            let runs: (left: Int, right: Int) = adjacentRuns(marker, in: units, start: start, end: end)
            if marker.qualifies(runs.left) && marker.qualifies(runs.right) {
                var result: [UInt16] = units
                result.removeSubrange(end..<(end + count))
                result.removeSubrange((start - count)..<start)
                return edit(result, start - count, end - start)
            }
            // Markers at both ends of the selection itself.
            if end - start >= 2 * count + 1 {
                let inner: (left: Int, right: Int) = selectionEdgeRuns(marker, in: units, start: start, end: end)
                if marker.qualifies(inner.left) && marker.qualifies(inner.right) {
                    var result: [UInt16] = units
                    result.removeSubrange((end - count)..<end)
                    result.removeSubrange(start..<(start + count))
                    return edit(result, start, end - start - 2 * count)
                }
            }
        }
        var result: [UInt16] = Array(units[0..<start])
        result.append(contentsOf: marker.units)
        result.append(contentsOf: units[start..<end])
        result.append(contentsOf: marker.units)
        result.append(contentsOf: units[end...])
        return edit(result, start + count, end - start)
    }

    /// Measures the marker runs at the two ends inside a range.
    ///
    /// - Parameters:
    ///   - marker: The marker.
    ///   - units: The text as code units.
    ///   - start: The start of the range.
    ///   - end: The end of the range.
    /// - Returns: The run length at the start and at the end; both are 0 when the
    ///   range is made only of stars.
    private static func selectionEdgeRuns(_ marker: InlineMarker, in units: [UInt16], start: Int, end: Int) -> (left: Int, right: Int) {
        if marker.isStar {
            var left: Int = 0
            var index: Int = start
            while index < end && units[index] == starUnit {
                left += 1
                index += 1
            }
            if left == end - start {
                return (0, 0)
            }
            var right: Int = 0
            index = end
            while index > start && units[index - 1] == starUnit {
                right += 1
                index -= 1
            }
            return (left, right)
        }
        let left: Int = hasMarker(marker, in: units, at: start) ? marker.count : 0
        let right: Int = hasMarker(marker, in: units, at: end - marker.count) ? marker.count : 0
        return (left, right)
    }

    /// Applies an inline marker at a caret.
    ///
    /// Removes an empty pair around the caret, unwraps the span on the same
    /// line that holds the caret, or inserts an empty pair.
    ///
    /// - Parameters:
    ///   - marker: The marker to toggle.
    ///   - units: The text as code units.
    ///   - caret: The caret offset.
    /// - Returns: The edit.
    private static func applyInlineAtCaret(_ marker: InlineMarker, to units: [UInt16], caret: Int) -> MarkdownEdit {
        let count: Int = marker.count
        let runs: (left: Int, right: Int) = adjacentRuns(marker, in: units, start: caret, end: caret)
        if marker.qualifies(runs.left) && marker.qualifies(runs.right) {
            var result: [UInt16] = units
            result.removeSubrange(caret..<(caret + count))
            result.removeSubrange((caret - count)..<caret)
            return edit(result, caret - count, 0)
        }
        let tokens: [(start: Int, end: Int)] = markerTokens(marker, in: units, caret: caret)
        var index: Int = 0
        while index + 1 < tokens.count {
            let opening: (start: Int, end: Int) = tokens[index]
            let closing: (start: Int, end: Int) = tokens[index + 1]
            if opening.end <= caret && caret <= closing.start {
                var result: [UInt16] = units
                result.removeSubrange(closing.start..<(closing.start + count))
                result.removeSubrange((opening.end - count)..<opening.end)
                return edit(result, caret - count, 0)
            }
            index += 2
        }
        var result: [UInt16] = Array(units[0..<caret])
        result.append(contentsOf: marker.units)
        result.append(contentsOf: marker.units)
        result.append(contentsOf: units[caret...])
        return edit(result, caret + count, 0)
    }

    /// Lists the marker tokens on the caret's line, in order, to be paired up.
    ///
    /// For star markers a token is a whole run of stars that qualifies for the
    /// marker; a lone star that starts a bulleted list item is skipped. A token
    /// that has the caret strictly inside it is skipped.
    ///
    /// - Parameters:
    ///   - marker: The marker.
    ///   - units: The text as code units.
    ///   - caret: The caret offset.
    /// - Returns: The start and end offsets of each token.
    private static func markerTokens(_ marker: InlineMarker, in units: [UInt16], caret: Int) -> [(start: Int, end: Int)] {
        let first: Int = lineStart(units, at: caret)
        let last: Int = lineEnd(units, at: caret)
        var tokens: [(start: Int, end: Int)] = []
        var index: Int = first
        while index < last {
            if marker.isStar {
                guard units[index] == starUnit else {
                    index += 1
                    continue
                }
                var stop: Int = index
                while stop < last && units[stop] == starUnit {
                    stop += 1
                }
                let isBullet: Bool = stop - index == 1 && stop < last && units[stop] == spaceUnit
                    && units[first..<index].allSatisfy { isBlankUnit($0) }
                let holdsCaret: Bool = index < caret && caret < stop
                if marker.qualifies(stop - index) && !isBullet && !holdsCaret {
                    tokens.append((index, stop))
                }
                index = stop
            } else if hasMarker(marker, in: units, at: index) && index + marker.count <= last {
                let holdsCaret: Bool = index < caret && caret < index + marker.count
                if !holdsCaret {
                    tokens.append((index, index + marker.count))
                }
                index += marker.count
            } else {
                index += 1
            }
        }
        return tokens
    }

    // MARK: - Line prefixes

    /// A kind of line prefix.
    private enum LineKind {
        /// A heading prefix.
        case heading
        /// A quote prefix.
        case quote
        /// A bulleted list prefix.
        case bulletedList
        /// A numbered list prefix.
        case numberedList
    }

    /// The prefix structure of one line.
    private struct LineInfo {
        /// The offset where the line starts.
        let start: Int
        /// The offset where the line's content ends, before any line break.
        let contentEnd: Int
        /// Whether the line holds only spaces and tabs.
        let isBlank: Bool
        /// The offset after the leading indentation.
        let indentEnd: Int
        /// The offset after all quote markers.
        let quoteEnd: Int
        /// The first quote marker, with its optional space.
        let firstQuote: Range<Int>?
        /// The heading prefix, when present.
        let heading: Range<Int>?
        /// The list prefix, when present.
        let list: Range<Int>?
        /// Whether the list prefix is numbered.
        let listIsNumbered: Bool
    }

    /// Parses the prefix structure of a line.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - start: The offset where the line starts.
    ///   - contentEnd: The offset where the line's content ends.
    /// - Returns: The line's structure.
    private static func parseLine(_ units: [UInt16], start: Int, contentEnd: Int) -> LineInfo {
        var position: Int = start
        while position < contentEnd && isBlankUnit(units[position]) {
            position += 1
        }
        let indentEnd: Int = position
        var firstQuote: Range<Int>?
        while position < contentEnd && units[position] == quoteUnit {
            let markerStart: Int = position
            position += 1
            if position < contentEnd && units[position] == spaceUnit {
                position += 1
            }
            if firstQuote == nil {
                firstQuote = markerStart..<position
            }
        }
        let quoteEnd: Int = position
        var heading: Range<Int>?
        var list: Range<Int>?
        var listIsNumbered: Bool = false
        for _ in 0..<2 {
            if heading == nil, let found = headingRange(units, at: position, end: contentEnd) {
                heading = found
                position = found.upperBound
            } else if list == nil, let found = listRange(units, at: position, end: contentEnd) {
                list = found.range
                listIsNumbered = found.isNumbered
                position = found.range.upperBound
            } else {
                break
            }
        }
        return LineInfo(
            start: start,
            contentEnd: contentEnd,
            isBlank: indentEnd == contentEnd,
            indentEnd: indentEnd,
            quoteEnd: quoteEnd,
            firstQuote: firstQuote,
            heading: heading,
            list: list,
            listIsNumbered: listIsNumbered
        )
    }

    /// Finds a heading prefix (`#` to `######` and a space) at a position.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - position: The offset to test.
    ///   - end: The end of the line's content.
    /// - Returns: The range of the hashes and the space, or `nil`.
    private static func headingRange(_ units: [UInt16], at position: Int, end: Int) -> Range<Int>? {
        var stop: Int = position
        while stop < end && units[stop] == hashUnit {
            stop += 1
        }
        let hashes: Int = stop - position
        if hashes >= 1 && hashes <= 6 && stop < end && units[stop] == spaceUnit {
            return position..<(stop + 1)
        }
        return nil
    }

    /// Finds a list prefix (`- `, `* `, `+ `, `1. ` or `1) `) at a position.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - position: The offset to test.
    ///   - end: The end of the line's content.
    /// - Returns: The prefix range and whether it is numbered, or `nil`.
    private static func listRange(_ units: [UInt16], at position: Int, end: Int) -> (range: Range<Int>, isNumbered: Bool)? {
        guard position < end else {
            return nil
        }
        let unit: UInt16 = units[position]
        // "-", "*", "+"
        if (unit == 45 || unit == 42 || unit == 43) && position + 1 < end && units[position + 1] == spaceUnit {
            return (position..<(position + 2), false)
        }
        var stop: Int = position
        while stop < end && units[stop] >= 48 && units[stop] <= 57 {
            stop += 1
        }
        // "." or ")" after the digits, then a space.
        if stop > position && stop + 1 < end && (units[stop] == 46 || units[stop] == 41) && units[stop + 1] == spaceUnit {
            return (position..<(stop + 2), true)
        }
        return nil
    }

    /// A text change at one place.
    private struct Replacement {
        /// The offset where the replaced range starts.
        let location: Int
        /// The length of the replaced range.
        let length: Int
        /// The code units that take its place.
        let units: [UInt16]

        /// The change in text length.
        var delta: Int { return units.count - length }
    }

    /// Tells whether a line already carries a kind of prefix.
    ///
    /// - Parameters:
    ///   - kind: The prefix kind.
    ///   - line: The line's structure.
    /// - Returns: `true` when the line has it.
    private static func has(_ kind: LineKind, _ line: LineInfo) -> Bool {
        switch kind {
        case .heading:
            // Only a level 2 heading counts, so other levels are replaced rather than removed.
            return line.heading?.count == 3
        case .quote:
            return line.firstQuote != nil
        case .bulletedList:
            return line.list != nil && !line.listIsNumbered
        case .numberedList:
            return line.list != nil && line.listIsNumbered
        }
    }

    /// Works out the change that adds or removes a prefix on one line.
    ///
    /// - Parameters:
    ///   - kind: The prefix kind.
    ///   - line: The line's structure.
    ///   - removing: Whether the prefix is taken off instead of put on.
    ///   - number: The list number to use for a numbered list.
    /// - Returns: The change, or `nil` when the line stays as it is.
    private static func replacement(for kind: LineKind, line: LineInfo, removing: Bool, number: Int) -> Replacement? {
        switch kind {
        case .heading:
            if removing {
                guard let range = line.heading else {
                    return nil
                }
                return Replacement(location: range.lowerBound, length: range.count, units: [])
            }
            let prefix: [UInt16] = units("## ")
            if let range = line.heading {
                return Replacement(location: range.lowerBound, length: range.count, units: prefix)
            }
            return Replacement(location: line.quoteEnd, length: 0, units: prefix)
        case .quote:
            if removing {
                guard let range = line.firstQuote else {
                    return nil
                }
                return Replacement(location: range.lowerBound, length: range.count, units: [])
            }
            if line.firstQuote != nil {
                return nil
            }
            return Replacement(location: line.indentEnd, length: 0, units: units("> "))
        case .bulletedList:
            if removing {
                guard let range = line.list else {
                    return nil
                }
                return Replacement(location: range.lowerBound, length: range.count, units: [])
            }
            let prefix: [UInt16] = units("- ")
            if let range = line.list {
                if !line.listIsNumbered {
                    return nil
                }
                return Replacement(location: range.lowerBound, length: range.count, units: prefix)
            }
            return Replacement(location: line.quoteEnd, length: 0, units: prefix)
        case .numberedList:
            if removing {
                guard let range = line.list else {
                    return nil
                }
                return Replacement(location: range.lowerBound, length: range.count, units: [])
            }
            let prefix: [UInt16] = units("\(number). ")
            if let range = line.list {
                return Replacement(location: range.lowerBound, length: range.count, units: prefix)
            }
            return Replacement(location: line.quoteEnd, length: 0, units: prefix)
        }
    }

    /// Lists the lines a selection touches.
    ///
    /// A non-empty selection that ends exactly at the start of a line does not
    /// include that line.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - range: The clamped selection.
    /// - Returns: The start and the content end of each line, in order.
    private static func touchedLines(_ units: [UInt16], range: NSRange) -> [(start: Int, contentEnd: Int)] {
        let firstStart: Int = lineStart(units, at: range.location)
        var lastReference: Int = NSMaxRange(range)
        if range.length > 0 && lastReference > 0 && units[lastReference - 1] == newlineUnit {
            lastReference -= 1
        }
        let lastStart: Int = lineStart(units, at: lastReference)
        var lines: [(start: Int, contentEnd: Int)] = []
        var start: Int = firstStart
        while true {
            let breakIndex: Int = lineEnd(units, at: start)
            var contentEnd: Int = breakIndex
            if breakIndex < units.count && contentEnd > start && units[contentEnd - 1] == returnUnit {
                contentEnd -= 1
            }
            lines.append((start, contentEnd))
            if start >= lastStart || breakIndex >= units.count {
                break
            }
            start = breakIndex + 1
        }
        return lines
    }

    /// Toggles a line prefix on the lines a selection touches.
    ///
    /// - Parameters:
    ///   - kind: The prefix kind.
    ///   - units: The text as code units.
    ///   - range: The clamped selection.
    /// - Returns: The edit.
    private static func applyLines(_ kind: LineKind, to units: [UInt16], range: NSRange) -> MarkdownEdit {
        let lines: [LineInfo] = touchedLines(units, range: range).map {
            parseLine(units, start: $0.start, contentEnd: $0.contentEnd)
        }
        let eligible: [LineInfo] = lines.count == 1 ? lines : lines.filter { !$0.isBlank }
        if eligible.isEmpty {
            return MarkdownEdit(text: string(units), selection: range)
        }
        let removing: Bool = eligible.allSatisfy { has(kind, $0) }
        var changes: [Replacement] = []
        var number: Int = 1
        for line in eligible {
            if let change = replacement(for: kind, line: line, removing: removing, number: number) {
                changes.append(change)
            }
            number += 1
        }
        var result: [UInt16] = units
        for change in changes.reversed() {
            result.replaceSubrange(change.location..<(change.location + change.length), with: change.units)
        }
        let totalDelta: Int = changes.reduce(0) { $0 + $1.delta }
        if range.length > 0 {
            let first: Int = lines[0].start
            let last: Int = lines[lines.count - 1].contentEnd + totalDelta
            return edit(result, first, last - first)
        }
        var caret: Int = range.location
        if let change = changes.first {
            if caret >= change.location && caret <= change.location + change.length {
                caret = change.location + change.units.count
            } else if caret > change.location + change.length {
                caret += change.delta
            }
        }
        return edit(result, caret, 0)
    }

    // MARK: - Link

    /// Wraps the selection as a link, or inserts a link template.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - range: The clamped selection.
    /// - Returns: The edit, with `url` selected for a non-empty selection and `text` selected otherwise.
    private static func applyLink(to units: [UInt16], range: NSRange) -> MarkdownEdit {
        let start: Int = range.location
        let end: Int = NSMaxRange(range)
        let label: [UInt16] = range.length == 0 ? self.units("text") : Array(units[start..<end])
        let target: [UInt16] = self.units("url")
        var result: [UInt16] = Array(units[0..<start])
        result.append(contentsOf: self.units("["))
        result.append(contentsOf: label)
        result.append(contentsOf: self.units("]("))
        result.append(contentsOf: target)
        result.append(contentsOf: self.units(")"))
        result.append(contentsOf: units[end...])
        if range.length == 0 {
            return edit(result, start + 1, label.count)
        }
        return edit(result, start + 1 + label.count + 2, target.count)
    }

    // MARK: - Table

    /// The table block inserted by the table action; it ends with a line feed.
    private static let tableBlock: String = [
        "| Column 1 | Column 2 | Column 3 |",
        "| -------- | -------- | -------- |",
        "|          |          |          |",
        "|          |          |          |",
        "",
    ].joined(separator: "\n")

    /// Replaces the selection with a table on its own paragraph.
    ///
    /// Blank lines are added before and after the table only where they are
    /// missing; line breaks that already follow the selection are collapsed
    /// into that single blank line.
    ///
    /// - Parameters:
    ///   - units: The text as code units.
    ///   - range: The clamped selection.
    /// - Returns: The edit, with the first header cell's text selected.
    private static func applyTable(to units: [UInt16], range: NSRange) -> MarkdownEdit {
        let start: Int = range.location
        var after: Int = NSMaxRange(range)
        var trailingBreaks: Int = 0
        var index: Int = start
        while index > 0 && (units[index - 1] == newlineUnit || units[index - 1] == returnUnit) {
            if units[index - 1] == newlineUnit {
                trailingBreaks += 1
            }
            index -= 1
        }
        let before: String
        if start == 0 || trailingBreaks >= 2 {
            before = ""
        } else if trailingBreaks == 1 {
            before = "\n"
        } else {
            before = "\n\n"
        }
        while after < units.count && (units[after] == newlineUnit || units[after] == returnUnit) {
            after += 1
        }
        let separator: String = after < units.count ? "\n" : ""
        var result: [UInt16] = Array(units[0..<start])
        result.append(contentsOf: self.units(before))
        result.append(contentsOf: self.units(tableBlock))
        result.append(contentsOf: self.units(separator))
        result.append(contentsOf: units[after...])
        return edit(result, start + before.utf16.count + 2, 8)
    }
}
