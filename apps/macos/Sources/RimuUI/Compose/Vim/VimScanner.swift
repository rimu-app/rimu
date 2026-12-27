import Foundation

/// A place in the text that steps through it as Vim's own motions do: over
/// every character and also over the end of each line, which counts as a blank.
struct VimScanner {
    /// What a step did.
    enum Step {
        /// It reached another character of the line.
        case character
        /// It reached the end of the line.
        case lineEnd
        /// It went to another line.
        case line
        /// It could not go on: the text ends there.
        case none
    }

    /// The text.
    let text: VimText
    /// Where it is.
    var index: Int

    /// Step forwards.
    ///
    /// - Returns: What the step did.
    @discardableResult
    mutating func stepForward() -> Step {
        guard text.isLineEnd(index) else {
            index = text.next(index)
            return text.isLineEnd(index) ? .lineEnd : .character
        }
        guard index < text.length else {
            return .none
        }
        index = text.next(index)
        return .line
    }

    /// Step backwards.
    ///
    /// - Returns: What the step did.
    @discardableResult
    mutating func stepBackward() -> Step {
        guard index > 0 else {
            return .none
        }
        let leavesLine: Bool = text.isLineStart(index)
        index = text.previous(index)
        return leavesLine ? .line : .character
    }

    /// Step forwards, over the end of a line that is not empty.
    ///
    /// - Returns: What the last step did.
    @discardableResult
    mutating func forwardOverLineEnd() -> Step {
        let step: Step = stepForward()
        return step == .lineEnd ? stepForward() : step
    }

    /// Step backwards, over the end of a line that is not empty.
    ///
    /// - Returns: What the last step did.
    @discardableResult
    mutating func backwardOverLineEnd() -> Step {
        let step: Step = stepBackward()
        return step == .line && !text.isLineStart(index) ? stepBackward() : step
    }

    /// Whether the scanner is on a space or tab.
    var isOnWhite: Bool {
        !text.isLineEnd(index) && text.kind(at: index, big: true) == .blank
    }

    /// Whether the scanner is on one of some signs.
    ///
    /// - Parameter signs: The signs, all of them ASCII.
    /// - Returns: `true` when the character here is one.
    func isOn(_ signs: String) -> Bool {
        text.sign(at: index).map { unit in signs.utf16.contains(unit) } ?? false
    }
}
