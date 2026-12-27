import Foundation

/// Where a motion leads, and what an operator takes on the way.
struct VimTarget: Equatable {
    /// How an operator counts the two ends.
    enum Reach: Equatable {
        /// Up to the later end, without the character there. When that is
        /// the start of a line, the line break before it stays too.
        case exclusive
        /// The same, but exactly up to there.
        case exact
        /// With the character at the later end.
        case inclusive
        /// Whole lines.
        case lines
    }

    /// Where the cursor goes.
    var index: Int
    /// What an operator takes.
    var reach: Reach
    /// Where an object starts; `nil` for the cursor's place.
    var start: Int?
    /// The column to keep from here on, if the motion sets one.
    var column: CGFloat?
    /// Whether it is an object without content: nothing is between `start` and `index`.
    var isEmpty: Bool = false
}

/// A part of the text for an operator.
struct VimRange: Equatable {
    /// Where it starts.
    let start: Int
    /// Where it ends: after its last character, or at the end of its last line, before the line break.
    let end: Int
    /// Whether it is whole lines.
    let isLinewise: Bool
    /// Where the cursor goes when it is copied: to the earlier end of the
    /// motion, which for whole lines need not be their start.
    let origin: Int
}

extension VimEngine {
    /// Move, extend the selection, or let the pending operator act on the way there.
    ///
    /// - Parameters:
    ///   - motion: The motion.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    mutating func run(_ motion: VimMotion, in context: VimContext) -> VimResponse {
        if let verb = pending.verb {
            return perform(.operate(verb, motion), in: context)
        }
        let count: Int? = pending.totalCount
        pending = VimPending()
        guard let target = target(of: motion, count: count, verb: nil, in: context) else {
            return VimResponse()
        }
        column = target.column
        if mode.isVisual, case .object = motion {
            if target.isEmpty {
                selectNothing(at: target.index)
                return VimResponse()
            }
            if let start = target.start {
                moveAnchor(to: start)
            }
            if target.reach == .lines {
                enter(.visualLine)
            } else {
                enter(.visual)
            }
        }
        move(to: target.index)
        return VimResponse()
    }

    /// Where a motion leads from the cursor.
    ///
    /// - Parameters:
    ///   - motion: The motion.
    ///   - count: Its count, if one was typed.
    ///   - verb: The operator that waits for it, if any.
    ///   - context: The text and its view.
    /// - Returns: The target, or `nil` when it leads nowhere.
    @MainActor
    func target(of motion: VimMotion, count: Int?, verb: VimOperator?, in context: VimContext) -> VimTarget? {
        let text: VimText = context.text
        let times: Int = count ?? 1
        switch motion {
        case .left, .right:
            return sideways(right: motion == .right, times: times, hasVerb: verb != nil, in: text)
        case .down(let withG):
            return vertical(lines: times, byScreen: withG || verb == nil, in: context)
        case .up(let withG):
            return vertical(lines: -times, byScreen: withG || verb == nil, in: context)
        case .halfPage(let down):
            let lines: Int = count ?? max(context.view.halfPageLines, 1)
            return vertical(lines: down ? lines : -lines, byScreen: true, in: context)
        case .wordForward(let big):
            if verb == .change, text.kind(at: cursor, big: true) != .blank {
                // "cw" leaves the white space after the word.
                return VimTarget(
                    index: text.wordEnd(from: cursor, count: times, big: big, stays: true) ?? cursor, reach: .inclusive)
            }
            let index: Int? = text.wordForward(from: cursor, count: times, big: big, staysInLine: verb != nil)
            return target(at: index, reach: .exclusive, hasVerb: verb != nil)
        case .wordBackward(let big):
            let earlier: (index: Int, isComplete: Bool) = text.wordBackward(from: cursor, count: times, big: big)
            return earlier.isComplete || verb == nil ? VimTarget(index: earlier.index, reach: .exclusive) : nil
        case .wordEnd(let big):
            return target(at: text.wordEnd(from: cursor, count: times, big: big), reach: .inclusive, hasVerb: verb != nil)
        case .previousWordEnd(let big):
            let earlier: (index: Int, isComplete: Bool) = text.previousWordEnd(from: cursor, count: times, big: big)
            return earlier.isComplete || verb == nil ? VimTarget(index: earlier.index, reach: .inclusive) : nil
        case .lineStart:
            return VimTarget(index: text.line(at: cursor).start, reach: .exclusive)
        case .firstNonBlank:
            return VimTarget(index: text.cursorPosition(text.firstNonBlank(text.line(at: cursor))), reach: .exclusive)
        case .lineEnd:
            guard let number = lastLine(ofCount: times, in: text) else {
                return nil
            }
            return VimTarget(index: text.lines[number].end, reach: .exact, column: .infinity)
        case .firstLine:
            return line(min(count ?? 1, text.lines.count) - 1, in: text)
        case .lastLine:
            return line(min(count ?? text.lines.count, text.lines.count) - 1, in: text)
        case .sentence(let forward):
            return text.sentence(from: cursor, count: times, forward: forward).map { index in
                VimTarget(index: index, reach: .exclusive)
            }
        case .paragraph(let forward):
            return text.paragraph(from: cursor, count: times, forward: forward).map { index in
                VimTarget(index: withinText(index, in: text), reach: .exclusive)
            }
        case .find(let find):
            return text.find(find, from: cursor, count: times, isAgain: false).map { index in
                VimTarget(index: index, reach: find.isForward ? .inclusive : .exclusive)
            }
        case .findAgain(let reversed):
            guard let find = reversed ? lastFind?.reversed : lastFind else {
                return nil
            }
            return text.find(find, from: cursor, count: times, isAgain: true).map { index in
                VimTarget(index: index, reach: find.isForward ? .inclusive : .exclusive)
            }
        case .object(let object):
            return text.range(
                of: object, cursor: cursor, anchor: mode.isVisual ? anchor : nil, selectsLines: mode == .visualLine, count: times
            ).map { range in
                var target: VimTarget = target(of: range, in: text)
                target.isEmpty = object.hasDelimiters && !range.isInclusive && range.start == range.end
                return target
            }
        }
    }

    /// The end of the text as a selection reaches it: its last character.
    ///
    /// - Parameters:
    ///   - index: Where a motion leads.
    ///   - text: The text.
    /// - Returns: The place, one back from the end of the text in the visual modes.
    private func withinText(_ index: Int, in text: VimText) -> Int {
        mode.isVisual && index == text.length && !text.isLineStart(index) ? text.previous(index) : index
    }

    /// The target of a motion that an operator goes on with even when it led nowhere.
    ///
    /// - Parameters:
    ///   - index: Where it led, if anywhere.
    ///   - reach: What an operator takes.
    ///   - hasVerb: Whether an operator waits.
    /// - Returns: The target, or `nil`.
    private func target(at index: Int?, reach: VimTarget.Reach, hasVerb: Bool) -> VimTarget? {
        guard let index else {
            return hasVerb ? VimTarget(index: cursor, reach: reach) : nil
        }
        return VimTarget(index: index, reach: reach)
    }

    /// The target of a text object.
    ///
    /// - Parameters:
    ///   - range: What it covers.
    ///   - text: The text.
    /// - Returns: The target: on its last character in Visual, where the selection includes the cursor.
    private func target(of range: VimObjectRange, in text: VimText) -> VimTarget {
        if range.isLinewise {
            return VimTarget(index: range.end, reach: .lines, start: range.start)
        }
        if range.isInclusive {
            return VimTarget(index: range.end, reach: .inclusive, start: range.start)
        }
        return VimTarget(
            index: mode.isVisual ? max(text.previous(range.end), range.start) : range.end, reach: .exclusive, start: range.start)
    }

    /// `h` and `l`, which stay in the line.
    ///
    /// - Parameters:
    ///   - right: The direction.
    ///   - times: How many characters.
    ///   - hasVerb: Whether an operator waits.
    ///   - text: The text.
    /// - Returns: The target, or `nil` at the end of the line.
    private func sideways(right: Bool, times: Int, hasVerb: Bool, in text: VimText) -> VimTarget? {
        let line: VimLine = text.line(at: cursor)
        var index: Int = cursor
        if right {
            // In Normal the cursor stops on the last character.
            let end: Int = hasVerb || mode.isVisual ? line.end : text.cursorPosition(line.end)
            index = text.advance(cursor, by: times, upTo: end).index
        } else {
            for _ in 0..<times where index > line.start {
                index = text.previous(index)
            }
        }
        return index == cursor && !hasVerb ? nil : VimTarget(index: index, reach: .exact)
    }

    /// `j`, `k` and half pages.
    ///
    /// - Parameters:
    ///   - lines: How many lines down, or up when negative.
    ///   - byScreen: Whether lines on screen count, not those of the text.
    ///   - context: The text and its view.
    /// - Returns: The target, or `nil` when there is no line there.
    @MainActor
    private func vertical(lines: Int, byScreen: Bool, in context: VimContext) -> VimTarget? {
        guard byScreen else {
            return VimPlainView(text: context.text).move(from: cursor, lines: lines, column: nil).map { move in
                VimTarget(index: move.index, reach: .lines)
            }
        }
        return context.view.move(from: cursor, lines: lines, column: column).map { move in
            VimTarget(index: move.index, reach: .exclusive, column: move.column)
        }
    }

    /// The last of some lines from the cursor's on: as many as there are,
    /// but not when the cursor is on the last one already.
    ///
    /// - Parameters:
    ///   - count: How many lines.
    ///   - text: The text.
    /// - Returns: Its number, or `nil`.
    func lastLine(ofCount count: Int, in text: VimText) -> Int? {
        let number: Int = text.lineNumber(at: cursor)
        let last: Int = text.lines.count - 1
        return count > 1 && number == last ? nil : min(number + count - 1, last)
    }

    /// The first character of a line, for `gg` and `G`.
    ///
    /// - Parameters:
    ///   - number: The line.
    ///   - text: The text.
    /// - Returns: The target.
    private func line(_ number: Int, in text: VimText) -> VimTarget {
        VimTarget(index: text.cursorPosition(text.firstNonBlank(text.lines[number])), reach: .lines)
    }

    // MARK: What an operator takes

    /// The part of the text between the cursor and a target.
    ///
    /// - Parameters:
    ///   - target: The target.
    ///   - verb: The operator.
    ///   - text: The text.
    /// - Returns: The range.
    func range(to target: VimTarget, verb: VimOperator, in text: VimText) -> VimRange {
        let origin: Int = target.start ?? cursor
        let start: Int = min(origin, target.index)
        let last: Int = max(origin, target.index)
        var end: Int = last
        switch target.reach {
        case .lines:
            return Self.lines(from: start, to: last, in: text)
        case .inclusive:
            end = text.isLineEnd(last) ? last : text.next(last)
        case .exact:
            break
        case .exclusive:
            guard text.isLineStart(last), text.lineNumber(at: start) != text.lineNumber(at: last) else {
                break
            }
            // Vim's rule for a motion that ends at the start of a line: the
            // line break before it stays, and from the start of a line it takes whole lines.
            let before: VimLine = text.lines[text.lineNumber(at: last) - 1]
            if text.isIndent(start, includingCharacter: false) {
                return Self.lines(from: start, to: before.start, in: text)
            }
            end = before.end
        }
        switch verb {
        case .delete:
            // Vi's rule: when nothing would be left of the lines, they go as a whole.
            if text.lineNumber(at: start) != text.lineNumber(at: end), text.isIndent(start, includingCharacter: false),
                text.substring(end, text.line(at: end).end).allSatisfy(\.isWhitespace)
            {
                return Self.lines(from: start, to: end, in: text)
            }
        case .change, .copy:
            break
        }
        return VimRange(start: start, end: end, isLinewise: false, origin: start)
    }

    /// Whole lines.
    ///
    /// - Parameters:
    ///   - start: An offset in the first line.
    ///   - end: An offset in the last line.
    ///   - text: The text.
    /// - Returns: The range.
    static func lines(from start: Int, to end: Int, in text: VimText) -> VimRange {
        VimRange(start: text.line(at: start).start, end: text.line(at: end).end, isLinewise: true, origin: start)
    }
}
