import Foundation

/// Finds the Markdown *marker characters* in a draft (heading hashes, emphasis
/// stars and underscores, strikethrough tildes, backticks, quote and list
/// markers, link and image punctuation, table pipes and the dashes of a
/// table's separator row) so the editor can draw them in text/tertiary. Pure and
/// line-based; code spans and fenced code are never parsed for other markers.
/// The same scan finds the styled spans (see `MarkdownStyles`).
public enum MarkdownMarkers {
    /// The UTF-16 ranges of every marker, sorted and non-overlapping.
    ///
    /// - Parameter text: The Markdown source.
    /// - Returns: The marker ranges (UTF-16 offsets, as `NSRange`).
    public static func ranges(in text: String) -> [NSRange] {
        scanner(for: text).ranges
    }

    /// Scan a whole text line by line.
    ///
    /// - Parameter text: The Markdown source.
    /// - Returns: The scanner holding the marker ranges, the raw style spans
    ///   and the fence delimiters found.
    static func scanner(for text: String) -> LineScanner {
        let units: [UInt16] = Array(text.utf16)
        var line: LineScanner = LineScanner(units: units, ranges: [])
        var fence: Int? = nil
        var lineStart: Int = 0
        while lineStart <= units.count {
            var lineEnd: Int = lineStart
            while lineEnd < units.count && units[lineEnd] != newline {
                lineEnd += 1
            }
            fence = line.scan(from: lineStart, to: lineEnd, fence: fence)
            lineStart = lineEnd + 1
        }
        return line
    }

    /// `\n`.
    static let newline: UInt16 = 0x0A
}

/// Scans one line, appending marker ranges.
struct LineScanner {
    /// The whole text.
    let units: [UInt16]
    /// The ranges found so far (appended to).
    var ranges: [NSRange]
    /// The style spans found so far, in scan order; spans may nest (bold
    /// inside a heading). `MarkdownStyles` flattens them.
    var spans: [MarkdownStyleRun] = []
    /// The backtick counts of the fence delimiter lines met so far: positive
    /// for a line that opens a fence, negative for one that closes it.
    var fenceDelimiters: [Int] = []

    /// Whether a unit is the given ASCII character.
    ///
    /// - Parameters:
    ///   - index: Position in the text.
    ///   - char: The character.
    /// - Returns: Whether they match (false when out of bounds).
    private func isChar(_ index: Int, _ char: Character) -> Bool {
        index >= 0 && index < units.count && units[index] == UInt16(char.asciiValue ?? 0)
    }

    /// Whether a unit is whitespace.
    ///
    /// - Parameter index: Position in the text.
    /// - Returns: True for space, tab, newline (and out of bounds).
    private func isSpace(_ index: Int) -> Bool {
        guard index >= 0 && index < units.count else {
            return true
        }
        let unit: UInt16 = units[index]
        return unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }

    /// Whether a unit is a letter or digit.
    ///
    /// - Parameter index: Position in the text.
    /// - Returns: True for alphanumerics.
    private func isWord(_ index: Int) -> Bool {
        guard index >= 0 && index < units.count, let scalar = Unicode.Scalar(units[index]) else {
            return false
        }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// The length of the run of a character starting at a position, bounded.
    ///
    /// - Parameters:
    ///   - start: Where the run starts.
    ///   - char: The character.
    ///   - end: The exclusive bound.
    /// - Returns: The run length (0 when none).
    private func run(at start: Int, of char: Character, to end: Int) -> Int {
        var n: Int = 0
        while start + n < end && isChar(start + n, char) {
            n += 1
        }
        return n
    }

    /// Record a marker range.
    ///
    /// - Parameters:
    ///   - start: Start offset.
    ///   - end: Exclusive end offset.
    private mutating func mark(_ start: Int, _ end: Int) {
        if end > start {
            ranges.append(NSRange(location: start, length: end - start))
        }
    }

    /// Record a style span.
    ///
    /// - Parameters:
    ///   - start: Start offset.
    ///   - end: Exclusive end offset.
    ///   - style: The style of the span.
    private mutating func style(_ start: Int, _ end: Int, _ style: MarkdownTextStyle) {
        if end > start {
            spans.append(MarkdownStyleRun(range: NSRange(location: start, length: end - start), style: style))
        }
    }

    /// Scan one line.
    ///
    /// - Parameters:
    ///   - start: Line start.
    ///   - end: Line end (exclusive, before the newline).
    ///   - fence: The open fence's backtick count, if inside one.
    /// - Returns: The fence state after the line.
    mutating func scan(from start: Int, to end: Int, fence: Int?) -> Int? {
        var i: Int = start
        while i < end && (isChar(i, " ") || isChar(i, "\t")) {
            i += 1
        }
        let ticks: Int = run(at: i, of: "`", to: end)
        if let open = fence {
            var tail: Int = i + ticks
            while tail < end && isSpace(tail) {
                tail += 1
            }
            style(start, end, .code)
            if ticks >= open && tail == end {
                mark(i, i + ticks)
                fenceDelimiters.append(-ticks)
                return nil
            }
            return open
        }
        if ticks >= 3 {
            mark(i, i + ticks)
            style(start, end, .code)
            fenceDelimiters.append(ticks)
            return ticks
        }
        if isChar(i, "|") && i < end {
            scanTableRow(from: i, to: end, lineStart: start)
            return nil
        }
        let content: Int = scanBlockPrefix(from: i, to: end)
        scanInline(from: content, to: end)
        return nil
    }

    /// Scan a pipe-table line (one whose first character is `|`): the whole
    /// line is a table span, every unescaped `|` is a marker, and in a
    /// separator row (`| --- | :-: |`) so are the dashes and colons. Cells
    /// are scanned for inline markers.
    ///
    /// - Parameters:
    ///   - start: Position of the first `|`.
    ///   - end: Line end.
    ///   - lineStart: Line start (before any indent).
    private mutating func scanTableRow(from start: Int, to end: Int, lineStart: Int) {
        style(lineStart, end, .table)
        var isSeparator: Bool = false
        var hasDash: Bool = false
        var probe: Int = start
        while probe < end && (isChar(probe, "|") || isChar(probe, "-") || isChar(probe, ":") || isSpace(probe)) {
            hasDash = hasDash || isChar(probe, "-")
            probe += 1
        }
        isSeparator = probe == end && hasDash
        var i: Int = start
        var cell: Int = start
        while i < end {
            if isChar(i, "\\") {
                i += 2
            } else if isChar(i, "|") {
                scanInline(from: cell, to: i)
                mark(i, i + 1)
                i += 1
                cell = i
            } else if isSeparator && (isChar(i, "-") || isChar(i, ":")) {
                var j: Int = i
                while j < end && (isChar(j, "-") || isChar(j, ":")) {
                    j += 1
                }
                mark(i, j)
                i = j
                cell = i
            } else {
                i += 1
            }
        }
        scanInline(from: cell, to: end)
    }

    /// Mark block markers (quotes, headings, list bullets) at the start of a line.
    ///
    /// - Parameters:
    ///   - start: First non-indent position.
    ///   - end: Line end.
    /// - Returns: Where the inline content starts.
    private mutating func scanBlockPrefix(from start: Int, to end: Int) -> Int {
        var i: Int = start
        while isChar(i, ">") && i < end {
            let next: Int = (i + 1 < end && isChar(i + 1, " ")) ? i + 2 : i + 1
            mark(i, next)
            i = next
            while i < end && (isChar(i, " ") || isChar(i, "\t")) && !isChar(i - 1, " ") {
                i += 1
            }
        }
        let hashes: Int = run(at: i, of: "#", to: end)
        if (1...6).contains(hashes) && i + hashes < end && isChar(i + hashes, " ") {
            mark(i, i + hashes + 1)
            style(i, end, .heading)
            return i + hashes + 1
        }
        if i + 1 < end && (isChar(i, "-") || isChar(i, "*") || isChar(i, "+")) && isChar(i + 1, " ") {
            mark(i, i + 2)
            return i + 2
        }
        var digits: Int = 0
        while i + digits < end && units[i + digits] >= 0x30 && units[i + digits] <= 0x39 {
            digits += 1
        }
        if digits > 0 && i + digits + 1 < end && isChar(i + digits, ".") && isChar(i + digits + 1, " ") {
            mark(i, i + digits + 2)
            return i + digits + 2
        }
        return i
    }

    /// The end of a code span opening at a position, if it closes on the line.
    ///
    /// - Parameters:
    ///   - start: Start of the opening backtick run.
    ///   - length: Its length.
    ///   - end: Line end.
    /// - Returns: The start of the closing run, or `nil`.
    private func codeClose(from start: Int, length: Int, to end: Int) -> Int? {
        var j: Int = start + length
        while j < end {
            if isChar(j, "`") {
                let n: Int = run(at: j, of: "`", to: end)
                if n == length {
                    return j
                }
                j += n
            } else {
                j += 1
            }
        }
        return nil
    }

    /// Find the emphasis closer for an opening run.
    ///
    /// - Parameters:
    ///   - start: Where to start looking (after the opener).
    ///   - char: `*` or `_`.
    ///   - length: The opener's run length.
    ///   - end: Line end.
    /// - Returns: The closer's start, or `nil`.
    private func emphasisClose(from start: Int, char: Character, length: Int, to end: Int) -> Int? {
        var j: Int = start
        while j < end {
            if isChar(j, "`") {
                let n: Int = run(at: j, of: "`", to: end)
                j = codeClose(from: j, length: n, to: end).map { $0 + n } ?? j + n
            } else if isChar(j, "\\") {
                j += 2
            } else if isChar(j, char) {
                let n: Int = run(at: j, of: char, to: end)
                let closes: Bool = !isSpace(j - 1) && (char == "*" || !isWord(j + n))
                if n == length && closes {
                    return j
                }
                j += n
            } else {
                j += 1
            }
        }
        return nil
    }

    /// Find the `~~` closing a strikethrough span.
    ///
    /// - Parameters:
    ///   - start: Where to start looking (after the opener).
    ///   - end: Line end.
    /// - Returns: The closer's start, or `nil`.
    private func strikeClose(from start: Int, to end: Int) -> Int? {
        var j: Int = start
        while j < end {
            if isChar(j, "`") {
                let n: Int = run(at: j, of: "`", to: end)
                j = codeClose(from: j, length: n, to: end).map { $0 + n } ?? j + n
            } else if isChar(j, "\\") {
                j += 2
            } else if isChar(j, "~") {
                let n: Int = run(at: j, of: "~", to: end)
                if n == 2 && j > start && !isSpace(j - 1) {
                    return j
                }
                j += n
            } else {
                j += 1
            }
        }
        return nil
    }

    /// Find a link's `]` and the `)` ending its destination.
    ///
    /// - Parameters:
    ///   - open: Position of `[`.
    ///   - end: Line end.
    /// - Returns: The `]` position and the position after `)`, or `nil`.
    private func linkEnds(open: Int, to end: Int) -> (close: Int, after: Int)? {
        var depth: Int = 0
        var j: Int = open
        while j < end {
            if isChar(j, "\\") {
                j += 2
                continue
            }
            if isChar(j, "[") {
                depth += 1
            } else if isChar(j, "]") {
                depth -= 1
                if depth == 0 {
                    break
                }
            }
            j += 1
        }
        guard j < end, isChar(j + 1, "("), j + 1 < end else {
            return nil
        }
        var parens: Int = 0
        var k: Int = j + 1
        while k < end {
            if isChar(k, "(") {
                parens += 1
            } else if isChar(k, ")") {
                parens -= 1
                if parens == 0 {
                    return (j, k + 1)
                }
            } else if isSpace(k) {
                return nil
            }
            k += 1
        }
        return nil
    }

    /// Mark the inline markers in a span of a line.
    ///
    /// - Parameters:
    ///   - start: Span start.
    ///   - end: Span end (exclusive).
    mutating func scanInline(from start: Int, to end: Int) {
        var i: Int = start
        while i < end {
            if isChar(i, "\\") {
                i += 2
            } else if isChar(i, "`") {
                let n: Int = run(at: i, of: "`", to: end)
                if let close = codeClose(from: i, length: n, to: end) {
                    mark(i, i + n)
                    style(i + n, close, .code)
                    mark(close, close + n)
                    i = close + n
                } else {
                    i += n
                }
            } else if isChar(i, "[") || (isChar(i, "!") && isChar(i + 1, "[") && i + 1 < end) {
                let bracket: Int = isChar(i, "[") ? i : i + 1
                if let ends = linkEnds(open: bracket, to: end) {
                    mark(i, bracket + 1)
                    scanInline(from: bracket + 1, to: ends.close)
                    mark(ends.close, ends.after)
                    i = ends.after
                } else {
                    i = bracket + 1
                }
            } else if isChar(i, "*") || isChar(i, "_") {
                let char: Character = isChar(i, "*") ? "*" : "_"
                let n: Int = run(at: i, of: char, to: end)
                let length: Int = min(n, 3)
                let opens: Bool = !isSpace(i + n) && i + n < end && (char == "*" || !isWord(i - 1))
                if opens, n <= 3, let close = emphasisClose(from: i + n, char: char, length: n, to: end) {
                    mark(i, i + n)
                    style(i + n, close, n == 1 ? .italic : (n == 2 ? .bold : [.bold, .italic]))
                    scanInline(from: i + n, to: close)
                    mark(close, close + n)
                    i = close + n
                } else {
                    i += max(length, n)
                }
            } else if isChar(i, "~") {
                let n: Int = run(at: i, of: "~", to: end)
                if n == 2, i + n < end, !isSpace(i + n), let close = strikeClose(from: i + n, to: end) {
                    mark(i, i + n)
                    style(i + n, close, .strikethrough)
                    scanInline(from: i + n, to: close)
                    mark(close, close + n)
                    i = close + n
                } else {
                    i += n
                }
            } else {
                i += 1
            }
        }
    }
}
