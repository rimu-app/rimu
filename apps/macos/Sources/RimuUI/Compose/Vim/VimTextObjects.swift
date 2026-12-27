import Foundation

/// A part of the text a command can act on: `iw`, `ap`, `i"`.
struct VimObject: Equatable {
    /// What it is.
    enum Kind: Equatable {
        /// `w`, and `W` when `big`.
        case word(big: Bool)
        /// `s`.
        case sentence
        /// `p`.
        case paragraph
        /// `"`, `'` or a backtick.
        case quotes(unichar)
        /// `(`, `[`, `{` or `<` with its other half.
        case brackets(open: unichar, close: unichar)
    }

    /// What it is.
    let kind: Kind
    /// Whether the white space, the quotes or the brackets around it belong to it (`a` instead of `i`).
    let isAround: Bool

    /// Whether quotes or brackets mark its ends, so that there can be nothing in it.
    var hasDelimiters: Bool {
        switch kind {
        case .word, .sentence, .paragraph:
            return false
        case .quotes, .brackets:
            return true
        }
    }

    /// The object a key stands for after `i` or `a`.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - isAround: Whether it came after `a`.
    /// - Returns: `nil` when the key is no object.
    init?(key: String, isAround: Bool) {
        self.isAround = isAround
        switch key {
        case "w":
            kind = .word(big: false)
        case "W":
            kind = .word(big: true)
        case "s":
            kind = .sentence
        case "p":
            kind = .paragraph
        case "\"", "'", "`":
            kind = .quotes(key.utf16.first ?? 0)
        case "(", ")", "b":
            kind = .brackets(open: 0x28, close: 0x29)
        case "[", "]":
            kind = .brackets(open: 0x5B, close: 0x5D)
        case "{", "}", "B":
            kind = .brackets(open: 0x7B, close: 0x7D)
        case "<", ">":
            kind = .brackets(open: 0x3C, close: 0x3E)
        default:
            // Deliberate fallback: every other key is no object.
            return nil
        }
    }
}

/// What a text object covers.
struct VimObjectRange: Equatable {
    /// Where it starts.
    var start: Int
    /// Where it ends: on its last character when `isInclusive`, else after it.
    var end: Int
    /// Whether the character at `end` belongs to it.
    var isInclusive: Bool
    /// Whether it is made of whole lines.
    var isLinewise: Bool = false
}

extension VimText {
    /// The object at the cursor.
    ///
    /// - Parameters:
    ///   - object: Which object.
    ///   - cursor: Where the cursor is.
    ///   - anchor: Where the selection starts in Visual mode, else `nil`; an
    ///     object asked for again there makes the selection longer.
    ///   - selectsLines: Whether whole lines are selected.
    ///   - count: How many of them.
    /// - Returns: What it covers, or `nil` when there is none.
    func range(of object: VimObject, cursor: Int, anchor: Int?, selectsLines: Bool, count: Int) -> VimObjectRange? {
        // A selection of one character is as good as none.
        let selected: Int? = anchor == cursor ? nil : anchor
        switch object.kind {
        case .word(let big):
            return word(at: cursor, anchor: selected, count: count, big: big, isAround: object.isAround)
        case .sentence:
            return sentence(at: cursor, anchor: selected, isVisual: anchor != nil, count: count, isAround: object.isAround)
        case .paragraph:
            return paragraph(at: cursor, anchor: anchor, selectsLines: selectsLines, count: count, isAround: object.isAround)
        case .quotes(let sign):
            return quotes(at: cursor, sign: sign, count: count, isAround: object.isAround)
        case .brackets(let open, let close):
            return brackets(
                at: cursor, anchor: selected, isVisual: anchor != nil, open: open, close: close, count: count,
                isAround: object.isAround)
        }
    }

    // MARK: Words

    /// `iw` and `aw`.
    ///
    /// - Parameters:
    ///   - cursor: Where the cursor is.
    ///   - anchor: The other end of a selection to extend, if any.
    ///   - count: How many words, each run of white space counting as one for `iw`.
    ///   - big: Whether words end at white space only.
    ///   - isAround: Whether white space beside the word belongs to it.
    /// - Returns: What it covers.
    private func word(at cursor: Int, anchor: Int?, count: Int, big: Bool, isAround: Bool) -> VimObjectRange? {
        var start: Int = anchor ?? cursor
        var end: Int = cursor
        var left: Int = count
        var takesWhiteBefore: Bool = false
        if anchor == nil {
            start = runStart(at: cursor, big: big)
            if (kind(at: start, big: big) == .blank) == isAround {
                guard let last = wordEnd(from: start, count: 1, big: big, stays: true, stopsAtEmptyLine: true),
                    !isAround || last < length || isLineStart(last)
                else {
                    // Only white space is left in the text.
                    return nil
                }
                end = last
            } else {
                end = lastBeforeNextWord(from: start, big: big)
                takesWhiteBefore = isAround
            }
            left -= 1
        }
        while left > 0 {
            var scanner: VimScanner = VimScanner(text: self, index: end)
            if let anchor, end < anchor {
                guard scanner.backwardOverLineEnd() != .none else {
                    return nil
                }
                if isAround {
                    let earlier: (index: Int, isComplete: Bool) = wordBackward(
                        from: scanner.index, count: 1, big: big, stays: true)
                    guard earlier.isComplete else {
                        return nil
                    }
                    end = earlier.index
                } else {
                    end = runStart(at: scanner.index, big: big)
                }
            } else {
                guard scanner.forwardOverLineEnd() != .none else {
                    return nil
                }
                let isOnWhite: Bool = kind(at: scanner.index, big: big) == .blank
                if isAround {
                    // White space with the word after it, or a word with the white space after it.
                    takesWhiteBefore = takesWhiteBefore || !isOnWhite
                    if isOnWhite {
                        guard let last = wordEnd(from: scanner.index, count: 1, big: big, stays: true, stopsAtEmptyLine: true),
                            last < length || isLineStart(last)
                        else {
                            return nil
                        }
                        end = last
                    } else {
                        end = lastBeforeNextWord(from: scanner.index, big: big)
                    }
                } else {
                    end = isOnWhite
                        ? lastBeforeNextWord(from: scanner.index, big: big)
                        : wordEnd(from: scanner.index, count: 1, big: big, stays: true, stopsAtEmptyLine: true) ?? scanner.index
                }
            }
            left -= 1
        }
        end = min(end, length)
        if takesWhiteBefore, kind(at: end, big: big) != .blank, !isLineStart(start), anchor == nil {
            // No white space after it: the white space before it goes, unless it indents the line.
            let before: Int = previous(start)
            if kind(at: before, big: big) == .blank {
                let white: Int = runStart(at: before, big: big)
                if !isLineStart(white) {
                    start = white
                }
            }
        }
        return VimObjectRange(start: start, end: end, isInclusive: true)
    }

    /// Where the run of one kind that holds an offset starts, in its line.
    ///
    /// - Parameters:
    ///   - index: The offset.
    ///   - big: Whether words end at white space only.
    /// - Returns: The start of the word or of the white space.
    private func runStart(at index: Int, big: Bool) -> Int {
        let kind: VimCharacterKind = self.kind(at: index, big: big)
        var start: Int = index
        while !isLineStart(start), self.kind(at: previous(start), big: big) == kind {
            start = previous(start)
        }
        return start
    }

    /// The last character before the next word, in the line of the first.
    ///
    /// - Parameters:
    ///   - index: Where to start.
    ///   - big: Whether words end at white space only.
    /// - Returns: Its offset.
    private func lastBeforeNextWord(from index: Int, big: Bool) -> Int {
        let next: Int = wordForward(from: index, count: 1, big: big, staysInLine: true) ?? length
        let end: Int = line(at: index).end
        return max(previous(min(next, end)), index)
    }

    // MARK: Sentences

    /// `is` and `as`.
    ///
    /// - Parameters:
    ///   - cursor: Where the cursor is.
    ///   - anchor: The other end of a selection to extend, if any.
    ///   - isVisual: Whether the object is selected.
    ///   - count: How many sentences; for `is` the white space between two counts as one.
    ///   - isAround: Whether the white space after the sentence belongs to it.
    /// - Returns: What it covers.
    private func sentence(at cursor: Int, anchor: Int?, isVisual: Bool, count: Int, isAround: Bool) -> VimObjectRange? {
        if let anchor {
            return extendedSentence(at: cursor, anchor: anchor, count: count, isAround: isAround)
        }
        let following: Int = sentence(from: cursor, count: 1, forward: true) ?? cursor
        var probe: VimScanner = VimScanner(text: self, index: cursor)
        while probe.isOnWhite, probe.forwardOverLineEnd() != .none {}
        let startsWhite: Bool = probe.index == following
        var start: Int = cursor
        var end: Int = following
        if startsWhite {
            start = firstWhite(before: cursor)
        } else {
            start = sentence(from: following, count: 1, forward: false) ?? following
            end = start
        }
        let steps: Int = isAround ? count * 2 : count - (startsWhite ? 1 : 0)
        if steps > 0 {
            end = sentenceForward(from: end, count: steps, startsAtSentence: true)
        } else {
            var last: VimScanner = VimScanner(text: self, index: end)
            last.backwardOverLineEnd()
            end = last.index
        }
        if isAround {
            var last: VimScanner = VimScanner(text: self, index: end)
            if startsWhite {
                last.index = firstWhite(before: end)
                if last.isOnWhite {
                    last.backwardOverLineEnd()
                }
                end = last.index
            } else if !last.isOnWhite {
                start = firstWhite(before: start)
            }
        }
        if isVisual {
            return start == end
                ? extendedSentence(
                    at: start, anchor: start, count: count, isAround: isAround, lookingFrom: probe.index, following: end)
                : VimObjectRange(start: start, end: end, isInclusive: true)
        }
        var after: VimScanner = VimScanner(text: self, index: end)
        let isAtEnd: Bool = after.forwardOverLineEnd() == .none
        return VimObjectRange(start: start, end: after.index, isInclusive: isAtEnd)
    }

    /// Make a selection longer by sentences.
    ///
    /// - Parameters:
    ///   - cursor: The end that moves.
    ///   - anchor: The end that stays.
    ///   - count: How many sentences.
    ///   - isAround: Whether white space goes with each.
    ///   - look: Where to look for the sentence, if not from the cursor.
    ///   - next: Where the next sentence starts, if that is known.
    /// - Returns: The selection, with the cursor as `end`.
    private func extendedSentence(
        at cursor: Int, anchor: Int, count: Int, isAround: Bool, lookingFrom look: Int? = nil, following next: Int? = nil
    ) -> VimObjectRange? {
        let steps: Int = isAround ? count * 2 : count
        let following: Int = next ?? sentence(from: cursor, count: 1, forward: true) ?? cursor
        guard cursor < anchor else {
            var probe: VimScanner = VimScanner(text: self, index: look ?? cursor)
            probe.forwardOverLineEnd()
            var startsAtSentence: Bool = true
            var position: Int = following
            if probe.index != following {
                startsAtSentence = false
                while probe.index < following {
                    if !probe.isOnWhite {
                        startsAtSentence = true
                        break
                    }
                    probe.forwardOverLineEnd()
                }
                position = startsAtSentence ? sentence(from: following, count: 1, forward: false) ?? following : cursor
            }
            let end: Int = sentenceForward(from: position, count: steps, startsAtSentence: startsAtSentence)
            return VimObjectRange(start: anchor, end: end, isInclusive: true)
        }
        var probe: VimScanner = VimScanner(text: self, index: cursor)
        probe.backwardOverLineEnd()
        var isAtStart: Bool = true
        var position: Int = following
        while probe.index < following {
            if !probe.isOnWhite {
                isAtStart = false
                break
            }
            probe.forwardOverLineEnd()
        }
        if !isAtStart {
            position = sentence(from: following, count: 1, forward: false) ?? following
            if position == cursor {
                isAtStart = true
            } else {
                position = sentence(from: position, count: 1, forward: true) ?? position
            }
        }
        for _ in 0..<steps {
            if isAtStart {
                position = firstWhite(before: position)
            }
            let isOnWhite: Bool = VimScanner(text: self, index: position).isOnWhite
            if !isAtStart || (!isAround && !isOnWhite) {
                position = sentence(from: position, count: 1, forward: false) ?? position
            }
            isAtStart.toggle()
        }
        return VimObjectRange(start: anchor, end: position, isInclusive: true)
    }

    /// Go over sentences and the white space between them in turn.
    ///
    /// - Parameters:
    ///   - start: Where to start.
    ///   - count: How many of both together.
    ///   - startsAtSentence: Whether a sentence comes first.
    /// - Returns: The last character passed.
    private func sentenceForward(from start: Int, count: Int, startsAtSentence: Bool) -> Int {
        var scanner: VimScanner = VimScanner(text: self, index: start)
        var isAtSentence: Bool = startsAtSentence
        for remaining in (0..<count).reversed() {
            scanner.index = sentence(from: scanner.index, count: 1, forward: true) ?? scanner.index
            if isAtSentence {
                scanner.index = firstWhite(before: scanner.index)
            }
            if remaining == 0 || isAtSentence {
                scanner.backwardOverLineEnd()
            }
            isAtSentence.toggle()
        }
        return scanner.index
    }

    /// Where the white space right before an offset starts.
    ///
    /// - Parameter index: The offset.
    /// - Returns: Its first character, or `index` without any.
    private func firstWhite(before index: Int) -> Int {
        var scanner: VimScanner = VimScanner(text: self, index: index)
        while scanner.backwardOverLineEnd() != .none {
            if !scanner.isOnWhite {
                scanner.forwardOverLineEnd()
                break
            }
        }
        return scanner.index
    }

    // MARK: Paragraphs

    /// `ip` and `ap`: whole lines.
    ///
    /// - Parameters:
    ///   - cursor: Where the cursor is.
    ///   - anchor: Where the selection starts in Visual mode, else `nil`.
    ///   - selectsLines: Whether whole lines are selected.
    ///   - count: How many paragraphs; for `ip` blank lines between two count as one.
    ///   - isAround: Whether the blank lines after the paragraph belong to it.
    /// - Returns: What it covers, or `nil` when there are not so many.
    private func paragraph(at cursor: Int, anchor: Int?, selectsLines: Bool, count: Int, isAround: Bool) -> VimObjectRange? {
        let number: Int = lineNumber(at: cursor)
        let last: Int = lines.count - 1
        if let anchor, lineNumber(at: anchor) != number {
            return extendedParagraph(at: number, anchor: anchor, count: count, isAround: isAround)
        }
        let startsBlank: Bool = isBlank(lines[number])
        var first: Int = number
        while first > 0, isBlank(lines[first - 1]) == startsBlank {
            first -= 1
        }
        // The last line before the first paragraph to take.
        var end: Int = first - 1
        while end < last, isBlank(lines[end + 1]) {
            end += 1
        }
        let steps: Int = isAround || !startsBlank ? count : count - 1
        for remaining in (0..<steps).reversed() {
            guard end < last else {
                return nil
            }
            let takesBlank: Bool = isAround || isBlank(lines[end + 1])
            if isAround || !takesBlank {
                end += 1
                while end < last, !isBlank(lines[end + 1]) {
                    end += 1
                }
            }
            if remaining == 0, startsBlank, isAround {
                break
            }
            while takesBlank, end < last, isBlank(lines[end + 1]) {
                end += 1
            }
        }
        if !startsBlank, isAround, !isBlank(lines[end]) {
            while first > 0, isBlank(lines[first - 1]) {
                first -= 1
            }
        }
        if selectsLines, first == end {
            // It is one line, which is selected already.
            return extendedParagraph(at: number, anchor: cursor, count: count, isAround: isAround)
                .map { VimObjectRange(start: $0.start, end: $0.end, isInclusive: true, isLinewise: true) }
        }
        return VimObjectRange(start: lines[first].start, end: lines[end].start, isInclusive: true, isLinewise: true)
    }

    /// Make a selection longer by paragraphs.
    ///
    /// - Parameters:
    ///   - number: The line of the end that moves.
    ///   - anchor: The end that stays.
    ///   - count: How many paragraphs.
    ///   - isAround: Whether blank lines go with each.
    /// - Returns: The selection, with the cursor as `end`, or `nil` at the end of the text.
    private func extendedParagraph(at number: Int, anchor: Int, count: Int, isAround: Bool) -> VimObjectRange? {
        let step: Int = number < lineNumber(at: anchor) ? -1 : 1
        let limit: Int = step < 0 ? 0 : lines.count - 1
        var line: Int = number
        for _ in 0..<count {
            guard line != limit else {
                return nil
            }
            var previousBlank: Bool?
            for _ in 0..<2 {
                line += step
                let isBlank: Bool = self.isBlank(lines[line])
                if previousBlank == isBlank {
                    line -= step
                    break
                }
                while line != limit, self.isBlank(lines[line + step]) == isBlank {
                    line += step
                }
                if !isAround || line == limit {
                    break
                }
                previousBlank = isBlank
            }
        }
        return VimObjectRange(start: anchor, end: lines[line].start, isInclusive: true, isLinewise: true)
    }

    // MARK: Quotes and brackets

    /// `i"` and `a"`: a quoted text in the cursor's line.
    ///
    /// - Parameters:
    ///   - cursor: Where the cursor is.
    ///   - sign: The quote sign.
    ///   - count: 2 with `i` takes the quotes, but no white space.
    ///   - isAround: Whether the quotes and white space beside them belong to it.
    /// - Returns: What it covers, or `nil` without a quoted text at or after the cursor.
    private func quotes(at cursor: Int, sign: unichar, count: Int, isAround: Bool) -> VimObjectRange? {
        let line: VimLine = self.line(at: cursor)
        var open: Int
        var close: Int
        if self.sign(at: cursor) == sign {
            // It may open or close: pair the quotes from the start of the line.
            open = line.start
            while true {
                guard let first = quote(sign, from: open, in: line, skipsEscaped: false), first <= cursor,
                    let second = quote(sign, from: next(first), in: line, skipsEscaped: true)
                else {
                    return nil
                }
                open = first
                close = second
                if cursor <= second {
                    break
                }
                open = next(second)
            }
        } else {
            guard let first = quote(sign, before: cursor, in: line) ?? quote(sign, from: cursor, in: line, skipsEscaped: false),
                let second = quote(sign, from: next(first), in: line, skipsEscaped: true)
            else {
                return nil
            }
            open = first
            close = second
        }
        if isAround {
            var end: Int = next(close)
            while end < line.end, kind(at: end, big: true) == .blank {
                end = next(end)
            }
            if end == next(close) {
                while open > line.start, kind(at: previous(open), big: true) == .blank {
                    open = previous(open)
                }
            }
            return VimObjectRange(start: open, end: end, isInclusive: false)
        }
        return count > 1
            ? VimObjectRange(start: open, end: next(close), isInclusive: false)
            : VimObjectRange(start: next(open), end: close, isInclusive: false)
    }

    /// The next quote sign in a line.
    ///
    /// - Parameters:
    ///   - sign: The sign.
    ///   - start: Where to start.
    ///   - line: The line.
    ///   - skipsEscaped: Whether one after a backslash does not count.
    /// - Returns: Its offset, or `nil`.
    private func quote(_ sign: unichar, from start: Int, in line: VimLine, skipsEscaped: Bool) -> Int? {
        var index: Int = start
        while index < line.end {
            if skipsEscaped, self.sign(at: index) == 0x5C {
                index = next(index)
            } else if self.sign(at: index) == sign {
                return index
            }
            index = next(index)
        }
        return nil
    }

    /// The last quote sign before the cursor that is not escaped.
    ///
    /// - Parameters:
    ///   - sign: The sign.
    ///   - cursor: Where the cursor is.
    ///   - line: The line.
    /// - Returns: Its offset, or `nil`.
    private func quote(_ sign: unichar, before cursor: Int, in line: VimLine) -> Int? {
        var index: Int = cursor
        while index > line.start {
            index = previous(index)
            var escapes: Int = 0
            while index - escapes > line.start, self.sign(at: index - escapes - 1) == 0x5C {
                escapes += 1
            }
            if escapes % 2 == 1 {
                index -= escapes
            } else if self.sign(at: index) == sign {
                return index
            }
        }
        return nil
    }

    /// `i(` and `a(`: the text in the brackets around the cursor.
    ///
    /// - Parameters:
    ///   - cursor: Where the cursor is.
    ///   - anchor: The other end of a selection, if any.
    ///   - isVisual: Whether the object is selected.
    ///   - open: The opening bracket.
    ///   - close: The closing bracket.
    ///   - count: How many pairs further out.
    ///   - isAround: Whether the brackets belong to it.
    /// - Returns: What it covers, or `nil` without such a pair.
    private func brackets(
        at cursor: Int, anchor: Int?, isVisual: Bool, open: unichar, close: unichar, count: Int, isAround: Bool
    ) -> VimObjectRange? {
        let oldStart: Int = min(cursor, anchor ?? cursor)
        let oldEnd: Int = max(cursor, anchor ?? cursor)
        var position: Int = oldStart
        if anchor == nil {
            if open == 0x7B, isIndent(position, includingCharacter: true) {
                position = min(firstNonBlank(line(at: position)), length)
            }
            if sign(at: position) == open {
                position = next(position)
            }
        }
        var pair: (open: Int, close: Int)?
        for _ in 0..<count {
            // Outside any pair the next one will do.
            guard let start = unclosed(open, close, before: position) ?? following(open, close, after: position) else {
                return nil
            }
            pair = closing(open, close, after: start).map { (start, $0) }
            position = start
        }
        guard var pair else {
            return nil
        }
        guard !isAround else {
            return VimObjectRange(start: pair.open, end: pair.close, isInclusive: true)
        }
        while true {
            var start: VimScanner = VimScanner(text: self, index: pair.open)
            start.forwardOverLineEnd()
            var end: VimScanner = VimScanner(text: self, index: pair.close)
            var takesBreak: Bool = isLineStart(end.index)
            end.backwardOverLineEnd()
            while isIndent(end.index, includingCharacter: true) {
                takesBreak = true
                if end.backwardOverLineEnd() != .character {
                    break
                }
            }
            if isVisual, start.index >= oldStart, end.index <= oldEnd, start.index < end.index {
                // No more than was selected: take the pair around it.
                guard let outer = unclosed(open, close, before: pair.open), let outerEnd = closing(open, close, after: outer) else {
                    return nil
                }
                pair = (outer, outerEnd)
                continue
            }
            if isVisual {
                guard start.index <= end.index else {
                    return VimObjectRange(start: start.index, end: start.index, isInclusive: false)
                }
                if takesBreak, !isLineEnd(end.index) {
                    end.stepForward()
                }
                return VimObjectRange(start: start.index, end: end.index, isInclusive: true)
            }
            if takesBreak {
                end.forwardOverLineEnd()
                return VimObjectRange(start: start.index, end: max(end.index, start.index), isInclusive: false)
            }
            return start.index <= end.index
                ? VimObjectRange(start: start.index, end: end.index, isInclusive: true)
                : VimObjectRange(start: start.index, end: start.index, isInclusive: false)
        }
    }

    /// Whether only white space is before an offset in its line.
    ///
    /// - Parameters:
    ///   - index: The offset.
    ///   - includingCharacter: Whether the character there must be white space too.
    /// - Returns: `true` in the indent of a line.
    func isIndent(_ index: Int, includingCharacter: Bool) -> Bool {
        let first: Int = firstNonBlank(line(at: index))
        return includingCharacter ? index < first : index <= first
    }

    /// The bracket before an offset that is still open there.
    ///
    /// - Parameters:
    ///   - open: The opening bracket.
    ///   - close: The closing bracket.
    ///   - index: The offset.
    /// - Returns: Its offset, or `nil`.
    private func unclosed(_ open: unichar, _ close: unichar, before index: Int) -> Int? {
        var depth: Int = 0
        var position: Int = index
        while position > 0 {
            position = previous(position)
            if sign(at: position) == close {
                depth += 1
            } else if sign(at: position) == open {
                if depth == 0 {
                    return position
                }
                depth -= 1
            }
        }
        return nil
    }

    /// The next pair of brackets after an offset.
    ///
    /// - Parameters:
    ///   - open: The opening bracket.
    ///   - close: The closing bracket.
    ///   - index: The offset.
    /// - Returns: Where it opens, or `nil`.
    private func following(_ open: unichar, _ close: unichar, after index: Int) -> Int? {
        var depth: Int = 0
        var position: Int = next(index)
        while position < length {
            if sign(at: position) == close {
                depth += 1
            } else if sign(at: position) == open {
                if depth == 0 {
                    return position
                }
                depth -= 1
            }
            position = next(position)
        }
        return nil
    }

    /// The bracket that closes another.
    ///
    /// - Parameters:
    ///   - open: The opening bracket.
    ///   - close: The closing bracket.
    ///   - index: Where the one to close is.
    /// - Returns: Its offset, or `nil`.
    private func closing(_ open: unichar, _ close: unichar, after index: Int) -> Int? {
        var depth: Int = 0
        var position: Int = next(index)
        while position < length {
            if sign(at: position) == open {
                depth += 1
            } else if sign(at: position) == close {
                if depth == 0 {
                    return position
                }
                depth -= 1
            }
            position = next(position)
        }
        return nil
    }
}
