import Foundation

// The motions that need only the text. They follow Vim's own rules, also
// where those are odd: an empty line is a word and a paragraph's end, a
// sentence ends at ".", "!" or "?" before white space.

extension VimText {
    // MARK: Words

    /// Go to the start of a later word (`w`).
    ///
    /// - Parameters:
    ///   - start: Where the cursor is.
    ///   - count: How many words.
    ///   - big: Whether words end at white space only (`W`).
    ///   - staysInLine: Whether the last word ends the motion at the end of
    ///     its line, as after an operator.
    /// - Returns: The offset, or `nil` when there is nothing after the cursor.
    func wordForward(from start: Int, count: Int, big: Bool, staysInLine: Bool) -> Int? {
        var scanner: VimScanner = VimScanner(text: self, index: start)
        for remaining in (0..<count).reversed() {
            let kind: VimCharacterKind = self.kind(at: scanner.index, big: big)
            let isOnLastLine: Bool = line(at: scanner.index).next == length && lines.last == line(at: scanner.index)
            var step: VimScanner.Step = scanner.stepForward()
            if step == .none || (step != .character && isOnLastLine) {
                return scanner.index > start ? scanner.index : nil
            }
            if step != .character, staysInLine, remaining == 0 {
                return scanner.index
            }
            if kind != .blank {
                while self.kind(at: scanner.index, big: big) == kind {
                    step = scanner.stepForward()
                    if step == .none || (step != .character && staysInLine && remaining == 0) {
                        return scanner.index
                    }
                }
            }
            while self.kind(at: scanner.index, big: big) == .blank, !isEmptyLine(scanner.index) {
                step = scanner.stepForward()
                if step == .none || scanner.index == length || (step != .character && staysInLine && remaining == 0) {
                    return scanner.index
                }
            }
        }
        return scanner.index
    }

    /// Go to the start of an earlier word (`b`).
    ///
    /// - Parameters:
    ///   - start: Where the cursor is.
    ///   - count: How many words.
    ///   - big: Whether words end at white space only (`B`).
    ///   - stays: Whether a cursor that is at the start of a word counts that word.
    /// - Returns: The offset, and whether there were so many words.
    func wordBackward(from start: Int, count: Int, big: Bool, stays: Bool = false) -> (index: Int, isComplete: Bool) {
        var scanner: VimScanner = VimScanner(text: self, index: start)
        var stays: Bool = stays
        for _ in 0..<count {
            let kind: VimCharacterKind = self.kind(at: scanner.index, big: big)
            guard scanner.stepBackward() != .none else {
                return (scanner.index, false)
            }
            var isOnEmptyLine: Bool = false
            if !stays || kind == .blank || self.kind(at: scanner.index, big: big) == kind {
                while self.kind(at: scanner.index, big: big) == .blank {
                    if isEmptyLine(scanner.index) {
                        isOnEmptyLine = true
                        break
                    }
                    guard scanner.stepBackward() != .none else {
                        return (scanner.index, true)
                    }
                }
                if !isOnEmptyLine, scanner.skip(self.kind(at: scanner.index, big: big), big: big, forward: false) {
                    return (scanner.index, true)
                }
            }
            if !isOnEmptyLine {
                scanner.stepForward()
            }
            stays = false
        }
        return (scanner.index, true)
    }

    /// Go to the last character of a word (`e`).
    ///
    /// - Parameters:
    ///   - start: Where the cursor is.
    ///   - count: How many words.
    ///   - big: Whether words end at white space only (`E`).
    ///   - stays: Whether a cursor that is on the last character of a word counts that word.
    ///   - stopsAtEmptyLine: Whether an empty line is a word.
    /// - Returns: The offset, which is the text's end when there is no such
    ///   word, or `nil` when there is nothing after the cursor.
    func wordEnd(from start: Int, count: Int, big: Bool, stays: Bool = false, stopsAtEmptyLine: Bool = false) -> Int? {
        var scanner: VimScanner = VimScanner(text: self, index: start)
        var stays: Bool = stays
        for _ in 0..<count {
            let kind: VimCharacterKind = self.kind(at: scanner.index, big: big)
            guard scanner.stepForward() != .none else {
                return scanner.index > start ? scanner.index : nil
            }
            var isOnEmptyLine: Bool = false
            if kind != .blank, self.kind(at: scanner.index, big: big) == kind {
                if scanner.skip(kind, big: big, forward: true) {
                    return scanner.index
                }
            } else if !stays || kind == .blank {
                while self.kind(at: scanner.index, big: big) == .blank {
                    if stopsAtEmptyLine, isEmptyLine(scanner.index) {
                        isOnEmptyLine = true
                        break
                    }
                    guard scanner.stepForward() != .none else {
                        return scanner.index
                    }
                }
                if !isOnEmptyLine, scanner.skip(self.kind(at: scanner.index, big: big), big: big, forward: true) {
                    return scanner.index
                }
            }
            if !isOnEmptyLine {
                scanner.stepBackward()
            }
            stays = false
        }
        return scanner.index
    }

    /// Go to the last character of an earlier word (`ge`).
    ///
    /// - Parameters:
    ///   - start: Where the cursor is.
    ///   - count: How many words.
    ///   - big: Whether words end at white space only (`gE`).
    ///   - staysInLine: Whether to stop at the start of the line.
    /// - Returns: The offset, and whether there were so many words.
    func previousWordEnd(
        from start: Int, count: Int, big: Bool, staysInLine: Bool = false
    ) -> (index: Int, isComplete: Bool) {
        var scanner: VimScanner = VimScanner(text: self, index: start)
        for _ in 0..<count {
            let kind: VimCharacterKind = self.kind(at: scanner.index, big: big)
            var step: VimScanner.Step = scanner.stepBackward()
            if step == .none {
                return (scanner.index, false)
            }
            if staysInLine, step == .line {
                return (scanner.index, true)
            }
            if kind != .blank {
                while self.kind(at: scanner.index, big: big) == kind {
                    step = scanner.stepBackward()
                    if step == .none || (staysInLine && step == .line) {
                        return (scanner.index, true)
                    }
                }
            }
            while self.kind(at: scanner.index, big: big) == .blank, !isEmptyLine(scanner.index) {
                step = scanner.stepBackward()
                if step == .none || (staysInLine && step == .line) {
                    return (scanner.index, true)
                }
            }
        }
        return (scanner.index, true)
    }

    // MARK: Sentences and paragraphs

    /// Go to the start of a sentence (`)` and `(`). A paragraph's end starts one too.
    ///
    /// - Parameters:
    ///   - start: Where the cursor is.
    ///   - count: How many sentences.
    ///   - forward: The direction.
    /// - Returns: The offset, or `nil` when there are not so many.
    func sentence(from start: Int, count: Int, forward: Bool) -> Int? {
        var scanner: VimScanner = VimScanner(text: self, index: start)
        var remaining: Int = count
        while remaining > 0 {
            let before: Int = scanner.index
            guard let skipsWhite = scanner.findSentence(forward: forward, isLast: remaining == 1) else {
                return nil
            }
            while skipsWhite, scanner.isOnWhite {
                if scanner.forwardOverLineEnd() == .none {
                    break
                }
            }
            if scanner.index != before {
                remaining -= 1
            } else if (forward ? scanner.forwardOverLineEnd() : scanner.backwardOverLineEnd()) == .none {
                // It is stuck at the end of the text.
                return remaining > 1 ? nil : scanner.index
            }
        }
        return scanner.index
    }

    /// Go to the empty line after or before a paragraph (`}` and `{`).
    ///
    /// - Parameters:
    ///   - start: Where the cursor is.
    ///   - count: How many paragraphs.
    ///   - forward: The direction.
    /// - Returns: The offset; the end of the text after its last paragraph,
    ///   or `nil` when there are not so many.
    func paragraph(from start: Int, count: Int, forward: Bool) -> Int? {
        var number: Int = lineNumber(at: start)
        for remaining in (0..<count).reversed() {
            var isFirst: Bool = true
            var passedText: Bool = false
            while true {
                passedText = passedText || !lines[number].isEmpty
                if !isFirst, passedText, lines[number].isEmpty {
                    break
                }
                isFirst = false
                let next: Int = number + (forward ? 1 : -1)
                guard lines.indices.contains(next) else {
                    if remaining > 0 {
                        return nil
                    }
                    break
                }
                number = next
            }
        }
        return forward && number == lines.count - 1 ? lines[number].end : lines[number].start
    }

    // MARK: In the line

    /// Find a character in the cursor's line (`f`, `t`, `F`, `T`).
    ///
    /// - Parameters:
    ///   - find: What to find, and how.
    ///   - start: Where the cursor is.
    ///   - count: Which one.
    ///   - isAgain: Whether the find is repeated (`;`): one that stops
    ///     before the character does not stop before the same one again.
    /// - Returns: The offset, or `nil` when the line has not so many.
    func find(_ find: VimFind, from start: Int, count: Int, isAgain: Bool) -> Int? {
        let line: VimLine = self.line(at: start)
        var index: Int = start
        var left: Int = count
        var isFirst: Bool = true
        while left > 0 {
            if find.isForward ? next(index) >= line.end : index <= line.start {
                return nil
            }
            index = find.isForward ? next(index) : previous(index)
            if character(at: index) == find.character, !(isAgain && isFirst && find.stopsBefore && count == 1) {
                left -= 1
            }
            isFirst = false
        }
        guard find.stopsBefore else {
            return index
        }
        return find.isForward ? previous(index) : next(index)
    }
}

extension VimScanner {
    /// Step over the characters of one kind.
    ///
    /// - Parameters:
    ///   - kind: The kind.
    ///   - big: Whether words end at white space only.
    ///   - forward: The direction.
    /// - Returns: Whether the text ended before another kind came.
    mutating func skip(_ kind: VimCharacterKind, big: Bool, forward: Bool) -> Bool {
        while text.kind(at: index, big: big) == kind {
            if (forward ? stepForward() : stepBackward()) == .none {
                return true
            }
        }
        return false
    }

    /// Find the next or previous start of a sentence, before the white space it follows.
    ///
    /// - Parameters:
    ///   - forward: The direction.
    ///   - isLast: Whether no further sentence is wanted, so that the end of
    ///     the text will do.
    /// - Returns: Whether white space is to be skipped now, or `nil` when there is no such sentence.
    fileprivate mutating func findSentence(forward: Bool, isLast: Bool) -> Bool? {
        if text.isLineEnd(index) {
            // From an empty line on to the next that is not.
            repeat {
                if (forward ? forwardOverLineEnd() : backwardOverLineEnd()) == .none {
                    break
                }
            } while text.isLineEnd(index)
            if forward {
                return true
            }
        } else if !forward {
            backwardOverLineEnd()
        }
        backOverSentenceEnd(forward: forward)
        let startLine: Int = text.lineNumber(at: index)
        while true {
            if text.isLineEnd(index) {
                let number: Int = text.lineNumber(at: index)
                if !forward, number != startLine {
                    index = text.lines[number].next
                }
                return true
            }
            if isOn(".!?") {
                var end: VimScanner = self
                var step: Step = .character
                repeat {
                    step = end.stepForward()
                } while step != .none && end.isOn(")]\"'")
                if step == .none || end.isOnWhite || text.isLineEnd(end.index) {
                    index = end.index
                    if text.isLineEnd(index) {
                        stepForward()
                    }
                    return true
                }
            }
            if (forward ? forwardOverLineEnd() : backwardOverLineEnd()) == .none {
                return isLast ? false : nil
            }
        }
    }

    /// Go back to the last character that is neither white space nor the end of a sentence.
    ///
    /// - Parameter forward: The direction of the search that follows.
    private mutating func backOverSentenceEnd(forward: Bool) {
        var foundEnd: Bool = false
        while isOnWhite || isOn(".!?)]\"'") {
            var before: VimScanner = self
            if before.backwardOverLineEnd() == .none || (forward && text.isEmptyLine(before.index)) || foundEnd {
                return
            }
            if isOn(".!?") {
                foundEnd = true
            }
            if isOn(")]\"'"), !before.isOn(".!?)]\"'") {
                return
            }
            index = before.index
        }
    }
}
