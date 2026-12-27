import Foundation

/// Vim's keys for a text: the modes, and commands made of counts, operators,
/// motions and objects.
///
/// The engine knows no view. It is handed each key with the text
/// (`handle(_:in:)`) and answers with at most one edit. When the view has
/// made that edit, `settle(in:)` puts the cursor where it belongs in the new
/// text; `cursor`, `selection(in:)` and `mode` then say what to show. It is a
/// value, so a view whose text refused the edit goes back to a copy.
struct VimEngine {
    /// The largest count; more only takes time.
    static let largestCount: Int = 9_999
    /// The most text one command puts in, in UTF-16 units.
    static let largestInsertion: Int = 1_000_000

    /// The mode.
    private(set) var mode: VimMode = .insert
    /// Where the cursor is; in Insert only right after `settle(in:)`.
    private(set) var cursor: Int = 0
    /// Where the selection starts in the visual modes.
    private(set) var anchor: Int = 0
    /// Whether Visual selects nothing at the cursor: an object without content, as `i"` between two quotes.
    private(set) var isSelectionEmpty: Bool = false
    /// The command typed so far.
    var pending: VimPending = VimPending()
    /// The column that `j` and `k` keep.
    var column: CGFloat?
    /// The last find, for `;` and `,`.
    var lastFind: VimFind?
    /// The last change, for `.`.
    var lastChange: VimChange?
    /// The typing since Insert was entered.
    var typing: VimTyping = VimTyping()
    /// Where the cursor goes once the edit is made.
    var landing: VimLanding?

    /// The keys of a command that is not complete yet ("2d").
    var pendingKeys: String {
        pending.keys
    }

    // MARK: Keys

    /// Handle a key.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do; then it calls `settle(in:)`.
    @MainActor
    mutating func handle(_ key: VimKey, in context: VimContext) -> VimResponse {
        switch mode {
        case .insert:
            guard key == .escape else {
                return VimResponse(isUsed: false)
            }
            return endTyping(in: context)
        case .normal, .visual, .visualLine:
            guard key == .escape else {
                return handleCommandKey(key, in: context)
            }
            if !pending.isEmpty {
                pending = VimPending()
                return VimResponse()
            }
            guard mode.isVisual else {
                return VimResponse(isUsed: false)
            }
            mode = .normal
            return VimResponse()
        }
    }

    /// Whether Esc has something to end here: typing, a selection or a half-typed command.
    var usesEscape: Bool {
        mode != .normal || !pending.isEmpty
    }

    // MARK: The view's side

    /// Put the cursor where it may stand in the text as it is now.
    ///
    /// - Parameter text: The text, after the edit.
    mutating func settle(in text: VimText) {
        if let landing {
            cursor = landing.index(in: text)
            self.landing = nil
        }
        switch mode {
        case .insert:
            cursor = text.snapped(cursor)
        case .normal:
            cursor = text.cursorPosition(cursor)
        case .visual, .visualLine:
            cursor = text.snapped(cursor)
            anchor = text.snapped(anchor)
        }
    }

    /// The selection to show: none in Normal, the characters or lines from
    /// `anchor` to `cursor`, both included, in the visual modes; none there
    /// either for an object without content.
    ///
    /// - Parameter text: The text.
    /// - Returns: The range.
    func selection(in text: VimText) -> NSRange {
        switch mode {
        case .insert, .normal:
            return NSRange(location: cursor, length: 0)
        case .visual:
            let start: Int = min(anchor, cursor)
            return NSRange(location: start, length: isSelectionEmpty ? 0 : text.next(max(anchor, cursor)) - start)
        case .visualLine:
            let start: Int = text.line(at: min(anchor, cursor)).start
            let last: VimLine = text.line(at: max(anchor, cursor))
            // An empty last line would not show without its line break.
            return NSRange(location: start, length: (last.isEmpty ? last.next : last.end) - start)
        }
    }

    /// Take over a selection or cursor that did not come from a command: a
    /// click, a selection with the mouse, a key with Command.
    ///
    /// - Parameters:
    ///   - range: The selection.
    ///   - cursorAtStart: Whether the selection grows at its start, so that the cursor is there.
    ///   - text: The text.
    mutating func select(_ range: NSRange, cursorAtStart: Bool = false, in text: VimText) {
        column = nil
        cursor = range.location
        guard mode != .insert else {
            return
        }
        pending = VimPending()
        isSelectionEmpty = false
        if range.length > 0 {
            mode = .visual
            let last: Int = text.previous(NSMaxRange(range))
            anchor = cursorAtStart ? last : range.location
            cursor = cursorAtStart ? range.location : last
        } else {
            mode = .normal
        }
        settle(in: text)
    }

    /// Drop a half-typed command.
    mutating func dropPending() {
        pending = VimPending()
    }

    /// Whether the cursor is at the start of the selection.
    var isCursorAtStart: Bool {
        mode.isVisual && cursor < anchor
    }

    /// Go to Normal at a place, as after an undo.
    ///
    /// - Parameters:
    ///   - index: The place.
    ///   - text: The text.
    mutating func rest(at index: Int, in text: VimText) {
        mode = .normal
        pending = VimPending()
        column = nil
        cursor = index
        settle(in: text)
    }

    /// Note an edit made while typing, so that `.` can repeat what was typed.
    ///
    /// - Parameters:
    ///   - range: What was replaced.
    ///   - length: The length of the new text.
    mutating func noteTyping(replacing range: NSRange, with length: Int) {
        if mode == .insert {
            typing.note(replacing: range, with: length)
        }
    }

    /// The text was replaced from outside: what was typed before is not in it any more.
    mutating func forgetTyping() {
        typing = VimTyping()
        pending = VimPending()
        column = nil
    }

    // MARK: For the commands

    /// Move the cursor without an edit.
    ///
    /// - Parameter index: Where to.
    mutating func move(to index: Int) {
        cursor = index
        isSelectionEmpty = false
    }

    /// Set where the selection starts.
    ///
    /// - Parameter index: The place.
    mutating func moveAnchor(to index: Int) {
        anchor = index
    }

    /// Change the mode.
    ///
    /// - Parameter mode: The new mode.
    mutating func enter(_ mode: VimMode) {
        self.mode = mode
        isSelectionEmpty = false
    }

    /// Select nothing in Visual, at a place between two characters.
    ///
    /// - Parameter index: The place.
    mutating func selectNothing(at index: Int) {
        mode = .visual
        anchor = index
        cursor = index
        isSelectionEmpty = true
    }
}

/// A command that is not complete yet.
struct VimPending: Equatable {
    /// What the next key belongs to.
    enum Prefix: Equatable {
        /// `g`.
        case go
        /// `f`, `t`, `F` or `T`: the character to find follows.
        case find(isForward: Bool, stopsBefore: Bool)
        /// `r`: the new character follows.
        case replace
        /// `i` or `a` after an operator or in Visual: an object follows.
        case object(isAround: Bool)
    }

    /// The count before the operator, or the only one.
    var count: Int?
    /// The operator.
    var verb: VimOperator?
    /// The count after the operator.
    var motionCount: Int?
    /// What the next key belongs to.
    var prefix: Prefix?
    /// The keys so far.
    var keys: String = ""

    /// Whether nothing was typed.
    var isEmpty: Bool {
        keys.isEmpty
    }

    /// Both counts as one ("2d3w" is 6), if any was typed.
    var totalCount: Int? {
        guard count != nil || motionCount != nil else {
            return nil
        }
        return min((count ?? 1) * (motionCount ?? 1), VimEngine.largestCount)
    }

    /// Add a digit to the count, if it is one there: 0 only after another digit.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether it was a digit of a count.
    mutating func takeDigit(_ key: String) -> Bool {
        let current: Int? = verb == nil ? count : motionCount
        guard key.utf8.count == 1, let digit = Int(key), digit > 0 || current != nil else {
            return false
        }
        let value: Int = min((current ?? 0) * 10 + digit, VimEngine.largestCount)
        if verb == nil {
            count = value
        } else {
            motionCount = value
        }
        return true
    }
}

/// What was typed since Insert was entered.
struct VimTyping: Equatable {
    /// The change it belongs to.
    var change: VimChange = VimChange(action: .insert(.before))
    /// Where the typed text is; empty before anything is typed.
    var range: NSRange?
    /// Whether the typing went on in another place, which ends the count.
    var hasMoved: Bool = false

    /// Note an edit. One beside or in the typed text belongs to it; one
    /// elsewhere starts anew there, as the cursor was moved.
    ///
    /// - Parameters:
    ///   - replaced: What was replaced.
    ///   - length: The length of the new text.
    mutating func note(replacing replaced: NSRange, with length: Int) {
        guard let typed = range else {
            range = NSRange(location: replaced.location, length: length)
            return
        }
        let replacedEnd: Int = NSMaxRange(replaced)
        guard replaced.location <= NSMaxRange(typed), replacedEnd >= typed.location else {
            range = NSRange(location: replaced.location, length: length)
            change = VimChange(action: .insert(.before))
            hasMoved = true
            return
        }
        let start: Int = min(typed.location, replaced.location)
        let end: Int = max(NSMaxRange(typed), replacedEnd) - replaced.length + length
        range = NSRange(location: start, length: max(end - start, 0))
    }
}

/// Where the cursor goes once an edit is made.
enum VimLanding: Equatable {
    /// To an offset.
    case at(Int)
    /// To the first character in the line of an offset that is not white space.
    case firstNonBlank(Int)
    /// One character back from an offset, but not to another line, as after Insert.
    case leftOf(Int)

    /// The offset in the text.
    ///
    /// - Parameter text: The text after the edit.
    /// - Returns: The cursor's place.
    func index(in text: VimText) -> Int {
        switch self {
        case .at(let index):
            return min(index, text.length)
        case .firstNonBlank(let index):
            return text.firstNonBlank(text.line(at: min(index, text.length)))
        case .leftOf(let index):
            let position: Int = min(index, text.length)
            return text.isLineStart(position) ? position : text.previous(position)
        }
    }
}
