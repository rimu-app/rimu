import Foundation

// The commands that change the text or copy from it. Each makes one edit, so
// that it is one step to undo and "." can make it again.

extension VimEngine {
    /// Carry out a change that was typed.
    ///
    /// - Parameters:
    ///   - action: What to do; the count is the pending one.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    mutating func perform(_ action: VimChange.Action, in context: VimContext) -> VimResponse {
        let change: VimChange = VimChange(action: action, count: pending.totalCount)
        pending = VimPending()
        column = nil
        return apply(change, in: context)
    }

    /// `r`, `~` or `J`, on the selection when there is one.
    ///
    /// - Parameters:
    ///   - alteration: Which.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    mutating func alter(_ alteration: VimAlteration, in context: VimContext) -> VimResponse {
        guard mode.isVisual else {
            return perform(.alter(alteration), in: context)
        }
        return perform(.alterSelection(alteration, selectionExtent(byLines: false, in: context.text)), in: context)
    }

    /// An operator on the selection.
    ///
    /// - Parameters:
    ///   - verb: The operator.
    ///   - byLines: Whether it takes the whole lines the selection reaches into.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    mutating func operateSelection(_ verb: VimOperator, byLines: Bool, in context: VimContext) -> VimResponse {
        perform(.operateSelection(verb, selectionExtent(byLines: byLines, in: context.text)), in: context)
    }

    /// How much is selected.
    ///
    /// - Parameters:
    ///   - byLines: Whether the whole lines count in Visual mode too.
    ///   - text: The text.
    /// - Returns: The extent.
    func selectionExtent(byLines: Bool, in text: VimText) -> VimExtent {
        if isSelectionEmpty {
            return VimExtent(lines: 1, characters: 0, isLinewise: byLines, isEmpty: true)
        }
        let start: Int = min(anchor, cursor)
        let end: Int = max(anchor, cursor)
        let first: Int = text.lineNumber(at: start)
        let last: Int = text.lineNumber(at: end)
        let from: Int = first == last ? start : text.lines[last].start
        return VimExtent(
            lines: last - first + 1, characters: text.advance(from, by: .max, upTo: text.next(end)).count,
            isLinewise: byLines || mode == .visualLine)
    }

    /// `.`: make the last change again, with a new count if one was typed.
    ///
    /// - Parameter context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    mutating func repeatLastChange(in context: VimContext) -> VimResponse {
        let count: Int? = pending.totalCount
        pending = VimPending()
        column = nil
        guard var change = lastChange else {
            return VimResponse()
        }
        change.count = count ?? change.count
        change.typed = change.typed ?? ""
        return apply(change, in: context)
    }

    /// Carry out a change.
    ///
    /// - Parameters:
    ///   - change: The change; one that has `typed` set puts that in instead of going to Insert.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func apply(_ change: VimChange, in context: VimContext) -> VimResponse {
        let text: VimText = context.text
        switch change.action {
        case .operate(let verb, let motion):
            guard let target = target(of: motion, count: change.count, verb: verb, in: context) else {
                return VimResponse()
            }
            return operate(verb, on: range(to: target, verb: verb, in: text), for: change, in: text)
        case .operateLines(let verb):
            guard let last = lastLine(ofCount: change.count ?? 1, in: text) else {
                return VimResponse()
            }
            return operate(verb, on: Self.lines(from: cursor, to: text.lines[last].start, in: text), for: change, in: text)
        case .insert(let place):
            return insert(at: place, for: change, in: text)
        case .paste(let before):
            guard let content = context.register else {
                return VimResponse()
            }
            lastChange = change
            return paste(content, before: before, count: change.count ?? 1, in: text)
        case .alter(let alteration):
            return alterAtCursor(alteration, for: change, in: text)
        case .operateSelection(let verb, let extent):
            let range: VimRange = selectedRange(extent, in: text)
            return operate(verb, on: range, for: change, in: text)
        case .alterSelection(let alteration, let extent):
            let range: VimRange = selectedRange(extent, byLines: alteration == .join, in: text)
            let start: Int = mode.isVisual ? min(anchor, cursor) : cursor
            enter(.normal)
            lastChange = change
            let response: VimResponse = alter(alteration, range, in: text)
            if response.edit == nil {
                landing = .at(extent.isLinewise ? text.line(at: start).start : start)
            }
            return response
        case .pasteOverSelection(let before, let extent):
            guard let content = context.register else {
                return VimResponse()
            }
            let range: VimRange = selectedRange(extent, in: text)
            enter(.normal)
            lastChange = change
            return paste(content, over: range, keepsRegister: before, count: change.count ?? 1, in: text)
        }
    }

    /// The selected part of the text, or as much from the cursor when a
    /// change of a selection is made again.
    ///
    /// - Parameters:
    ///   - extent: How much.
    ///   - byLines: Whether to take whole lines even when characters are selected.
    ///   - text: The text.
    /// - Returns: The range.
    private func selectedRange(_ extent: VimExtent, byLines: Bool = false, in text: VimText) -> VimRange {
        var start: Int = mode.isVisual ? min(anchor, cursor) : cursor
        var end: Int
        if mode.isVisual {
            end = max(anchor, cursor)
        } else {
            let number: Int = min(text.lineNumber(at: cursor) + extent.lines, text.lines.count) - 1
            let from: Int = extent.lines == 1 ? cursor : text.lines[number].start
            end = text.advance(from, by: max(extent.characters - 1, 0), upTo: text.lines[number].end).index
            // With fewer lines left than were selected the end can be before the cursor.
            (start, end) = (min(start, end), max(start, end))
        }
        guard extent.isLinewise || byLines else {
            return VimRange(
                start: start, end: extent.isEmpty ? start : text.next(end), isLinewise: false,
                origin: start)
        }
        // Copying from below leaves the cursor in its column, as in Vim.
        let endsAbove: Bool = mode.isVisual && cursor < anchor && text.lineNumber(at: cursor) != text.lineNumber(at: anchor)
        return Self.lines(from: endsAbove ? cursor : text.line(at: start).start, to: end, in: text)
    }

    // MARK: Operators

    /// Delete, change or copy a part of the text.
    ///
    /// - Parameters:
    ///   - verb: Which.
    ///   - range: The part.
    ///   - change: The change it belongs to.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func operate(
        _ verb: VimOperator, on range: VimRange, for change: VimChange, in text: VimText
    ) -> VimResponse {
        enter(.normal)
        let isEmpty: Bool = range.start == range.end && !range.isLinewise
        landing = .at(range.start)
        let content: VimRegisterContent = VimRegisterContent(
            text: text.substring(range.start, range.end) + (range.isLinewise ? "\n" : ""), isLinewise: range.isLinewise)
        switch verb {
        case .copy:
            guard !isEmpty else {
                return VimResponse()
            }
            landing = .at(range.origin)
            return VimResponse(register: content, copiesToClipboard: true)
        case .delete:
            guard !isEmpty else {
                return VimResponse()
            }
            lastChange = change
            return VimResponse(edit: deletion(of: range, in: text), register: content)
        case .change:
            let typed: String = change.typed ?? ""
            let edit: VimEdit = VimEdit(
                range: NSRange(location: range.start, length: range.end - range.start), replacement: typed)
            if change.typed == nil {
                startTyping(for: change, at: range.start)
            } else {
                landing = .leftOf(range.start + typed.utf16.count)
                lastChange = change
            }
            return VimResponse(
                edit: edit.range.length == 0 && typed.isEmpty ? nil : edit, register: isEmpty ? nil : content)
        }
    }

    /// The edit that deletes a part of the text. Whole lines go with a line break.
    ///
    /// - Parameters:
    ///   - range: The part.
    ///   - text: The text.
    /// - Returns: The edit.
    private mutating func deletion(of range: VimRange, in text: VimText) -> VimEdit {
        var start: Int = range.start
        var end: Int = range.end
        landing = .at(start)
        if range.isLinewise {
            let last: VimLine = text.line(at: end)
            landing = .firstNonBlank(start)
            if last.next > last.end {
                end = last.next
            } else if start > 0 {
                // The last lines go with the line break before them.
                start = text.previous(start)
                landing = .firstNonBlank(start)
            }
        }
        return VimEdit(range: NSRange(location: start, length: end - start), replacement: "")
    }

    // MARK: Typing

    /// Go to Insert.
    ///
    /// - Parameters:
    ///   - change: The change the typing belongs to.
    ///   - index: Where typing starts, after the edit.
    private mutating func startTyping(for change: VimChange, at index: Int) {
        enter(.insert)
        typing = VimTyping(change: change)
        landing = .at(index)
    }

    /// `i`, `a`, `I`, `A`, `o` and `O`.
    ///
    /// - Parameters:
    ///   - place: Where.
    ///   - change: The change it is.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func insert(at place: VimInsertion, for change: VimChange, in text: VimText) -> VimResponse {
        let line: VimLine = text.line(at: cursor)
        let index: Int
        switch place {
        case .before:
            index = cursor
        case .after:
            index = text.isLineEnd(cursor) ? cursor : text.next(cursor)
        case .lineStart:
            index = text.firstNonBlank(line)
        case .lineEnd, .lineBelow:
            index = line.end
        case .lineAbove:
            index = line.start
        }
        guard let typed = change.typed else {
            switch place {
            case .before, .after, .lineStart, .lineEnd:
                startTyping(for: change, at: index)
                return VimResponse()
            case .lineBelow, .lineAbove:
                startTyping(for: change, at: place == .lineBelow ? index + 1 : index)
                return VimResponse(edit: VimEdit(range: NSRange(location: index, length: 0), replacement: "\n"))
            }
        }
        lastChange = change
        let copies: Int = Self.copies(of: typed, count: change.count ?? 1)
        let added: String
        var end: Int
        switch place {
        case .before, .after, .lineStart, .lineEnd:
            added = String(repeating: typed, count: copies)
            end = index + added.utf16.count
        case .lineBelow:
            added = String(repeating: "\n" + typed, count: copies)
            end = index + added.utf16.count
        case .lineAbove:
            added = String(repeating: typed + "\n", count: copies)
            end = index + added.utf16.count - 1
        }
        guard !added.isEmpty else {
            return VimResponse()
        }
        end = max(end, 0)
        landing = .leftOf(end)
        return VimResponse(edit: VimEdit(range: NSRange(location: index, length: 0), replacement: added))
    }

    /// Esc in Insert: to Normal, one character back, after what was typed
    /// was put in as often as the count says.
    ///
    /// - Parameter context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    mutating func endTyping(in context: VimContext) -> VimResponse {
        let text: VimText = context.text
        let position: Int = context.selection.location
        let range: NSRange = typing.range ?? NSRange(location: position, length: 0)
        let isKnown: Bool = NSMaxRange(range) <= text.length
        let typed: String = isKnown ? text.string.substring(with: range) : ""
        var change: VimChange = typing.change
        change.typed = typed
        let hasMoved: Bool = typing.hasMoved
        // Opening the editor and leaving it again is no change to repeat.
        if typing.range != nil || change.action != .insert(.before) {
            lastChange = change
        }
        typing = VimTyping()
        enter(.normal)
        column = nil
        landing = .leftOf(position)
        guard case .insert(let place) = change.action, let count = change.count, count > 1, !hasMoved, !typed.isEmpty else {
            return VimResponse()
        }
        let piece: String
        switch place {
        case .before, .after, .lineStart, .lineEnd:
            piece = typed
        case .lineBelow, .lineAbove:
            piece = "\n" + typed
        }
        let added: String = String(repeating: piece, count: Self.copies(of: piece, count: count - 1))
        landing = .leftOf(NSMaxRange(range) + added.utf16.count)
        return VimResponse(edit: VimEdit(range: NSRange(location: NSMaxRange(range), length: 0), replacement: added))
    }

    /// How often a text is put in: as the count says, up to a sensible length.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - count: The count.
    /// - Returns: The number of copies, at least 1.
    private static func copies(of text: String, count: Int) -> Int {
        max(min(count, largestInsertion / max(text.utf16.count, 1)), 1)
    }

    // MARK: Paste

    /// `p` and `P`.
    ///
    /// - Parameters:
    ///   - content: What to put in.
    ///   - before: Whether it goes before the cursor or its line.
    ///   - count: How often.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func paste(_ content: VimRegisterContent, before: Bool, count: Int, in text: VimText) -> VimResponse {
        let added: String = String(repeating: content.text, count: Self.copies(of: content.text, count: count))
        let index: Int
        guard content.isLinewise else {
            index = before || text.isLineEnd(cursor) ? cursor : text.next(cursor)
            landing = added.contains(where: \.isNewline) ? .at(index) : .leftOf(index + added.utf16.count)
            return VimResponse(edit: VimEdit(range: NSRange(location: index, length: 0), replacement: added))
        }
        let line: VimLine = text.line(at: cursor)
        if !before, line.next == line.end {
            // Under the last line, which has no line break of its own.
            landing = .firstNonBlank(line.end + 1)
            return VimResponse(
                edit: VimEdit(range: NSRange(location: line.end, length: 0), replacement: "\n" + String(added.dropLast())))
        }
        index = before ? line.start : line.next
        landing = .firstNonBlank(index)
        return VimResponse(edit: VimEdit(range: NSRange(location: index, length: 0), replacement: added))
    }

    /// `p` and `P` in Visual: put the text in place of the selection.
    ///
    /// - Parameters:
    ///   - content: What to put in.
    ///   - range: The selection.
    ///   - keepsRegister: Whether what was there is not kept for the next `p`.
    ///   - count: How often.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func paste(
        _ content: VimRegisterContent, over range: VimRange, keepsRegister: Bool, count: Int, in text: VimText
    ) -> VimResponse {
        let replaced: VimRegisterContent = VimRegisterContent(
            text: text.substring(range.start, range.end) + (range.isLinewise ? "\n" : ""), isLinewise: range.isLinewise)
        var added: String = String(repeating: content.text, count: Self.copies(of: content.text, count: count))
        switch (content.isLinewise, range.isLinewise) {
        case (true, true):
            added = String(added.dropLast())
            landing = .firstNonBlank(range.start)
        case (true, false):
            // The lines stand on their own between what is left of the line.
            added = "\n" + added
            landing = .firstNonBlank(range.start + 1)
        case (false, _):
            landing = added.contains(where: \.isNewline) ? .at(range.start) : .leftOf(range.start + added.utf16.count)
        }
        return VimResponse(
            edit: VimEdit(range: NSRange(location: range.start, length: range.end - range.start), replacement: added),
            register: keepsRegister || range.start == range.end ? nil : replaced)
    }

    // MARK: Altering

    /// `r`, `~` and `J` at the cursor.
    ///
    /// - Parameters:
    ///   - alteration: Which.
    ///   - change: The change it is.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func alterAtCursor(_ alteration: VimAlteration, for change: VimChange, in text: VimText) -> VimResponse {
        let line: VimLine = text.line(at: cursor)
        let count: Int = change.count ?? 1
        switch alteration {
        case .replace(let character):
            let reached: (index: Int, count: Int) = text.advance(cursor, by: count, upTo: line.end)
            guard reached.count == count else {
                return VimResponse()
            }
            lastChange = change
            if character == "\n" {
                landing = .at(cursor + 1)
                return VimResponse(
                    edit: VimEdit(range: NSRange(location: cursor, length: reached.index - cursor), replacement: "\n"))
            }
            let response: VimResponse = alter(
                alteration, VimRange(start: cursor, end: reached.index, isLinewise: false, origin: cursor), in: text)
            landing = .leftOf(cursor + character.utf16.count * count)
            return response
        case .toggleCase:
            let end: Int = text.advance(cursor, by: count, upTo: line.end).index
            guard end > cursor else {
                return VimResponse()
            }
            lastChange = change
            let response: VimResponse = alter(alteration, VimRange(start: cursor, end: end, isLinewise: false, origin: cursor), in: text)
            // A change of case may change the length ("ŉ").
            landing = .at(end + (response.edit.map { $0.replacement.utf16.count - $0.range.length } ?? 0))
            return response
        case .join:
            let first: Int = text.lineNumber(at: cursor)
            guard first < text.lines.count - 1 else {
                return VimResponse()
            }
            lastChange = change
            let last: Int = min(first + max(count, 2), text.lines.count) - 1
            return alter(alteration, Self.lines(from: line.start, to: text.lines[last].start, in: text), in: text)
        }
    }

    /// `r`, `~` and `J` on a part of the text.
    ///
    /// - Parameters:
    ///   - alteration: Which.
    ///   - range: The part.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func alter(_ alteration: VimAlteration, _ range: VimRange, in text: VimText) -> VimResponse {
        landing = .at(range.start)
        switch alteration {
        case .replace(let character):
            return replaceCharacters(of: range, in: text) { _ in character }
        case .toggleCase:
            return replaceCharacters(of: range, in: text, with: Self.togglingCase)
        case .join:
            return join(range, in: text)
        }
    }

    /// Replace every character of a part of the text except line breaks.
    ///
    /// - Parameters:
    ///   - range: The part.
    ///   - text: The text.
    ///   - replacement: Gives the new text of a character.
    /// - Returns: What the view is to do.
    private func replaceCharacters(
        of range: VimRange, in text: VimText, with replacement: (String) -> String
    ) -> VimResponse {
        var result: String = ""
        var index: Int = range.start
        while index < range.end {
            let character: String = text.character(at: index)
            result += text.isLineEnd(index) ? character : replacement(character)
            index = text.next(index)
        }
        return VimResponse(
            edit: VimEdit(range: NSRange(location: range.start, length: range.end - range.start), replacement: result))
    }

    /// A character in the other case.
    ///
    /// - Parameter character: The character; anything longer (an image) stays as it is.
    /// - Returns: The character in upper or lower case.
    private static func togglingCase(_ character: String) -> String {
        guard character.count == 1 else {
            return character
        }
        let upper: String = character.uppercased()
        let toggled: String = character == upper ? character.lowercased() : upper
        return toggled.count == 1 ? toggled : character
    }

    /// Make one line of several: one space takes the place of each line
    /// break and the white space after it, none where there is one already.
    ///
    /// - Parameters:
    ///   - range: The lines; the one below joins when it is only one.
    ///   - text: The text.
    /// - Returns: What the view is to do.
    private mutating func join(_ range: VimRange, in text: VimText) -> VimResponse {
        let first: Int = text.lineNumber(at: range.start)
        let last: Int = min(max(text.lineNumber(at: range.end), first + 1), text.lines.count - 1)
        guard last > first else {
            return VimResponse()
        }
        let start: Int = text.lines[first].end
        var added: String = ""
        // What the joined line ends with so far.
        var tail: Character? = text.substring(text.lines[first].start, start).last
        var isEmpty: Bool = tail == nil
        for number in (first + 1)...last {
            let line: VimLine = text.lines[number]
            let content: String = text.substring(text.firstNonBlank(line), line.end)
            landing = .at(start + added.utf16.count)
            if let character = content.first {
                if character != ")", !isEmpty, tail != " ", tail != "\t" {
                    added += " "
                }
                isEmpty = false
            }
            added += content
            tail = content.last ?? tail
        }
        return VimResponse(
            edit: VimEdit(range: NSRange(location: start, length: text.lines[last].end - start), replacement: added))
    }
}
