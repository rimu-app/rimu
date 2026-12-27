import Foundation

/// What the keys do in a text with Vim mode.
public enum VimMode: CaseIterable, Equatable, Sendable {
    /// Keys type text.
    case insert
    /// Keys are commands.
    case normal
    /// Commands act on the selected characters.
    case visual
    /// Commands act on the selected lines.
    case visualLine

    /// The mode's name, as the editors show it.
    var title: String {
        switch self {
        case .insert: return "INSERT"
        case .normal: return "NORMAL"
        case .visual: return "VISUAL"
        case .visualLine: return "VISUAL LINE"
        }
    }

    /// The mode's name as VoiceOver says it.
    var spokenTitle: String {
        switch self {
        case .insert: return "Insert mode"
        case .normal: return "Normal mode"
        case .visual: return "Visual mode"
        case .visualLine: return "Visual line mode"
        }
    }

    /// Whether text is selected.
    var isVisual: Bool {
        switch self {
        case .insert, .normal: return false
        case .visual, .visualLine: return true
        }
    }
}

/// A key press for the engine.
enum VimKey: Equatable {
    /// A key that types something: the Latin character it stands for as a
    /// command, and what it really types.
    case character(String, typed: String)
    /// A key with Control, by its Latin letter.
    case control(String)
    /// Esc.
    case escape
    /// Return.
    case enter
    /// The arrows.
    case left, right, up, down
}

/// What happens to the text a motion or an object covers.
enum VimOperator: Equatable {
    /// `d`.
    case delete
    /// `c`: delete, then type.
    case change
    /// `y`.
    case copy
}

/// A character to find in the line.
struct VimFind: Equatable {
    /// The character.
    let character: String
    /// Whether it is after the cursor.
    let isForward: Bool
    /// Whether the cursor stops beside it (`t`), not on it.
    let stopsBefore: Bool

    /// The same in the other direction (`,`).
    var reversed: VimFind {
        VimFind(character: character, isForward: !isForward, stopsBefore: stopsBefore)
    }
}

/// Where a command takes the cursor.
enum VimMotion: Equatable {
    /// `h` and `l`.
    case left, right
    /// `j` and `k`, by the lines on screen. After an operator they take
    /// whole lines, up to their line breaks, unless they were typed with `g`.
    case down(withG: Bool), up(withG: Bool)
    /// `w`, `b`, `e` and `ge`, or `W`, `B`, `E` and `gE`.
    case wordForward(big: Bool), wordBackward(big: Bool), wordEnd(big: Bool), previousWordEnd(big: Bool)
    /// `0`, `^` and `$`.
    case lineStart, firstNonBlank, lineEnd
    /// `gg` and `G`: the first and the last line, or the one a count names.
    case firstLine, lastLine
    /// `)` and `(`.
    case sentence(forward: Bool)
    /// `}` and `{`.
    case paragraph(forward: Bool)
    /// `f`, `t`, `F` and `T`.
    case find(VimFind)
    /// `;` and `,`.
    case findAgain(reversed: Bool)
    /// Ctrl+D and Ctrl+U.
    case halfPage(down: Bool)
    /// `iw` and the like.
    case object(VimObject)
}

/// Where typing starts.
enum VimInsertion: Equatable {
    /// `i` and `a`.
    case before, after
    /// `I` and `A`.
    case lineStart, lineEnd
    /// `o` and `O`: on a line of its own.
    case lineBelow, lineAbove
}

/// How much text a command in Visual mode acted on, to repeat it elsewhere.
struct VimExtent: Equatable {
    /// How many lines the selection reached into.
    let lines: Int
    /// How many characters it had in its last line.
    let characters: Int
    /// Whether it was of whole lines.
    let isLinewise: Bool
    /// Whether nothing was selected, as in an empty pair of quotes.
    var isEmpty: Bool = false
}

/// A change of the text that `.` can repeat.
struct VimChange: Equatable {
    /// What it does.
    enum Action: Equatable {
        /// An operator with a motion or an object.
        case operate(VimOperator, VimMotion)
        /// An operator on whole lines (`dd`).
        case operateLines(VimOperator)
        /// Typing.
        case insert(VimInsertion)
        /// `p` and `P`.
        case paste(before: Bool)
        /// `r`, `~` or `J` at the cursor.
        case alter(VimAlteration)
        /// An operator on a selection.
        case operateSelection(VimOperator, VimExtent)
        /// `r`, `~` or `J` on a selection.
        case alterSelection(VimAlteration, VimExtent)
        /// `p` or `P` over a selection.
        case pasteOverSelection(before: Bool, VimExtent)
    }

    /// What it does.
    let action: Action
    /// The count typed with it, if any.
    var count: Int?
    /// What was typed until Esc, for a change that goes to Insert.
    var typed: String?
}

/// A change of characters where they stand.
enum VimAlteration: Equatable {
    /// `r`: every character becomes this one.
    case replace(String)
    /// `~`: upper case becomes lower case and the other way round.
    case toggleCase
    /// `J`: lines become one.
    case join
}

/// Text that was copied or deleted.
struct VimRegisterContent: Equatable, Sendable {
    /// The text; whole lines end with a line break.
    let text: String
    /// Whether it is whole lines.
    let isLinewise: Bool
}

/// The replacement of a part of the text.
struct VimEdit: Equatable {
    /// What is replaced.
    let range: NSRange
    /// The new text.
    let replacement: String
}

/// A step through the undo history.
enum VimHistoryStep: Equatable {
    /// `u`, so many times.
    case undo(Int)
    /// Ctrl+R, so many times.
    case redo(Int)
}

/// What a key asks of the view. The cursor, the selection and the mode are
/// the engine's own, after `VimEngine.settle(in:)`.
struct VimResponse: Equatable {
    /// Whether the key was used: typed text and an Esc that has nothing to end are not.
    var isUsed: Bool = true
    /// The edit to make.
    var edit: VimEdit?
    /// What to keep for `p`.
    var register: VimRegisterContent?
    /// Whether that also goes to the clipboard.
    var copiesToClipboard: Bool = false
    /// The undo steps to take.
    var history: VimHistoryStep?
}

/// Where a move by lines on screen ends.
struct VimVerticalMove: Equatable {
    /// The offset.
    let index: Int
    /// The column to aim for in the next such move.
    let column: CGFloat
}

/// What only the view that shows the text knows.
@MainActor
protocol VimView {
    /// Move by lines as they are on screen, as far as there are any.
    ///
    /// - Parameters:
    ///   - index: Where the cursor is.
    ///   - lines: How many lines down, or up when negative.
    ///   - column: The column to keep; infinite for the end of each line,
    ///     `nil` for the cursor's own.
    /// - Returns: Where it ends, which may be after the last character of a
    ///   line, or `nil` when there is no line there.
    func move(from index: Int, lines: Int, column: CGFloat?) -> VimVerticalMove?

    /// How many lines half of what is visible has, at least 1.
    var halfPageLines: Int { get }
}

/// A view without wrapped lines: every line is one on screen, and every
/// character one column wide.
struct VimPlainView: VimView {
    /// The text.
    let text: VimText
    /// How many lines half a page has.
    var halfPageLines: Int = 10

    /// Move by the text's own lines.
    ///
    /// - Parameters:
    ///   - index: Where the cursor is.
    ///   - lines: How many lines down, or up when negative.
    ///   - column: The column to keep, if any.
    /// - Returns: Where it ends.
    func move(from index: Int, lines: Int, column: CGFloat?) -> VimVerticalMove? {
        let number: Int = text.lineNumber(at: index)
        let target: Int = min(max(number + lines, 0), text.lines.count - 1)
        guard target != number else {
            return nil
        }
        let from: VimLine = text.lines[number]
        let kept: CGFloat = column ?? CGFloat(text.advance(from.start, by: .max, upTo: index).count)
        let steps: Int = kept.isFinite ? Int(kept) : .max
        let line: VimLine = text.lines[target]
        return VimVerticalMove(index: text.advance(line.start, by: steps, upTo: line.end).index, column: kept)
    }
}

/// What a key is handled with.
struct VimContext {
    /// The text.
    let text: VimText
    /// The view's selection; the engine reads the cursor from it in Insert.
    let selection: NSRange
    /// What `p` puts in, if anything was copied or deleted yet.
    let register: VimRegisterContent?
    /// The view.
    let view: any VimView
}
