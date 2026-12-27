import Foundation

// How keys become commands.

extension VimEngine {
    /// Handle a key in Normal or Visual, except Esc.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do. Every key counts as used, so none types anything.
    @MainActor
    mutating func handleCommandKey(_ key: VimKey, in context: VimContext) -> VimResponse {
        switch key {
        case .character(let command, let typed):
            if let prefix = pending.prefix {
                return finish(prefix, command: command, typed: typed, in: context)
            }
            return handleCharacter(command, in: context)
        case .enter:
            guard pending.prefix == .replace else {
                return cancel()
            }
            return finish(.replace, command: "\n", typed: "\n", in: context)
        case .control(let letter):
            return handleControl(letter, in: context)
        case .left:
            return arrow(.left, in: context)
        case .right:
            return arrow(.right, in: context)
        case .up:
            return arrow(.up(withG: false), in: context)
        case .down:
            return arrow(.down(withG: false), in: context)
        case .escape:
            // `handle(_:in:)` deals with it before.
            return cancel()
        }
    }

    /// Drop the command typed so far.
    ///
    /// - Returns: Nothing to do.
    private mutating func cancel() -> VimResponse {
        pending = VimPending()
        return VimResponse()
    }

    /// An arrow moves as its letter does; where a character is awaited it ends the command.
    ///
    /// - Parameters:
    ///   - motion: The motion.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func arrow(_ motion: VimMotion, in context: VimContext) -> VimResponse {
        pending.prefix == nil ? run(motion, in: context) : cancel()
    }

    /// Handle a key with Control.
    ///
    /// - Parameters:
    ///   - letter: Its letter.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func handleControl(_ letter: String, in context: VimContext) -> VimResponse {
        guard pending.verb == nil, pending.prefix == nil else {
            return cancel()
        }
        switch letter {
        case "d":
            return run(.halfPage(down: true), in: context)
        case "u":
            return run(.halfPage(down: false), in: context)
        case "r" where !mode.isVisual:
            let count: Int = pending.totalCount ?? 1
            pending = VimPending()
            return VimResponse(history: .redo(count))
        default:
            // Deliberate fallback: other keys with Control do nothing here.
            return cancel()
        }
    }

    /// Complete a command whose last key was awaited.
    ///
    /// - Parameters:
    ///   - prefix: What the key belongs to.
    ///   - command: The key as a command.
    ///   - typed: What it types.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func finish(
        _ prefix: VimPending.Prefix, command: String, typed: String, in context: VimContext
    ) -> VimResponse {
        switch prefix {
        case .go:
            guard let motion = Self.motion(afterG: command) else {
                return cancel()
            }
            return run(motion, in: context)
        case .find(let isForward, let stopsBefore):
            guard !typed.isEmpty else {
                // A dead key: its letter is still to come.
                return VimResponse()
            }
            let find: VimFind = VimFind(character: typed, isForward: isForward, stopsBefore: stopsBefore)
            lastFind = find
            return run(.find(find), in: context)
        case .replace:
            guard !typed.isEmpty else {
                return VimResponse()
            }
            return alter(.replace(typed), in: context)
        case .object(let isAround):
            guard let object = VimObject(key: command, isAround: isAround) else {
                return cancel()
            }
            return run(.object(object), in: context)
        }
    }

    /// Handle a character that starts a command or goes on with one.
    ///
    /// - Parameters:
    ///   - key: The character.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func handleCharacter(_ key: String, in context: VimContext) -> VimResponse {
        if pending.takeDigit(key) {
            pending.keys += key
            return VimResponse()
        }
        if let prefix = prefix(for: key) {
            pending.prefix = prefix
            pending.keys += key
            return VimResponse()
        }
        if let motion = Self.motion(for: key) {
            return run(motion, in: context)
        }
        if mode.isVisual {
            return handleSelectionCommand(key, in: context)
        }
        if let verb = Self.verb(for: key) {
            guard let earlier = pending.verb else {
                pending.verb = verb
                pending.keys += key
                return VimResponse()
            }
            return earlier == verb ? perform(.operateLines(verb), in: context) : cancel()
        }
        guard pending.verb == nil else {
            return cancel()
        }
        return handleNormalCommand(key, in: context)
    }

    /// A command of Normal that is neither a motion nor an operator.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func handleNormalCommand(_ key: String, in context: VimContext) -> VimResponse {
        switch key {
        case "i": return perform(.insert(.before), in: context)
        case "a": return perform(.insert(.after), in: context)
        case "I": return perform(.insert(.lineStart), in: context)
        case "A": return perform(.insert(.lineEnd), in: context)
        case "o": return perform(.insert(.lineBelow), in: context)
        case "O": return perform(.insert(.lineAbove), in: context)
        case "x": return perform(.operate(.delete, .right), in: context)
        case "X": return perform(.operate(.delete, .left), in: context)
        case "s": return perform(.operate(.change, .right), in: context)
        case "S": return perform(.operateLines(.change), in: context)
        case "D": return perform(.operate(.delete, .lineEnd), in: context)
        case "C": return perform(.operate(.change, .lineEnd), in: context)
        case "Y": return perform(.operateLines(.copy), in: context)
        case "J": return perform(.alter(.join), in: context)
        case "~": return perform(.alter(.toggleCase), in: context)
        case "p": return perform(.paste(before: false), in: context)
        case "P": return perform(.paste(before: true), in: context)
        case "v", "V":
            pending = VimPending()
            moveAnchor(to: cursor)
            enter(key == "v" ? .visual : .visualLine)
            return VimResponse()
        case "u":
            let count: Int = pending.totalCount ?? 1
            pending = VimPending()
            return VimResponse(history: .undo(count))
        case ".":
            return repeatLastChange(in: context)
        default:
            // Deliberate fallback: every other key does nothing in Normal.
            return cancel()
        }
    }

    /// A command that acts on the selection.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - context: The text and its view.
    /// - Returns: What the view is to do.
    @MainActor
    private mutating func handleSelectionCommand(_ key: String, in context: VimContext) -> VimResponse {
        switch key {
        case "d", "x": return operateSelection(.delete, byLines: false, in: context)
        case "D", "X": return operateSelection(.delete, byLines: true, in: context)
        case "c", "s": return operateSelection(.change, byLines: false, in: context)
        case "C", "S": return operateSelection(.change, byLines: true, in: context)
        case "y": return operateSelection(.copy, byLines: false, in: context)
        case "Y": return operateSelection(.copy, byLines: true, in: context)
        case "J": return alter(.join, in: context)
        case "~": return alter(.toggleCase, in: context)
        case "p", "P":
            let extent: VimExtent = selectionExtent(byLines: false, in: context.text)
            return perform(.pasteOverSelection(before: key == "P", extent), in: context)
        case "o", "O":
            let start: Int = anchor
            moveAnchor(to: cursor)
            move(to: start)
            return cancel()
        case "v", "V":
            let chosen: VimMode = key == "v" ? .visual : .visualLine
            enter(mode == chosen ? .normal : chosen)
            return cancel()
        default:
            // Deliberate fallback: every other key does nothing in Visual.
            return cancel()
        }
    }

    // MARK: The keys' meanings

    /// The operator a key stands for.
    ///
    /// - Parameter key: The key.
    /// - Returns: The operator, or `nil`.
    private static func verb(for key: String) -> VimOperator? {
        switch key {
        case "d": return .delete
        case "c": return .change
        case "y": return .copy
        default:
            // Deliberate fallback: every other key is no operator.
            return nil
        }
    }

    /// What a key awaits another key for.
    ///
    /// - Parameter key: The key.
    /// - Returns: The prefix, or `nil` when the key stands alone.
    private func prefix(for key: String) -> VimPending.Prefix? {
        switch key {
        case "g": return .go
        case "f": return .find(isForward: true, stopsBefore: false)
        case "F": return .find(isForward: false, stopsBefore: false)
        case "t": return .find(isForward: true, stopsBefore: true)
        case "T": return .find(isForward: false, stopsBefore: true)
        case "r" where pending.verb == nil: return .replace
        case "i" where pending.verb != nil || mode.isVisual: return .object(isAround: false)
        case "a" where pending.verb != nil || mode.isVisual: return .object(isAround: true)
        default:
            // Deliberate fallback: every other key stands alone.
            return nil
        }
    }

    /// The motion a key stands for.
    ///
    /// - Parameter key: The key.
    /// - Returns: The motion, or `nil`.
    private static func motion(for key: String) -> VimMotion? {
        switch key {
        case "h": return .left
        case "l": return .right
        case "j": return .down(withG: false)
        case "k": return .up(withG: false)
        case "w": return .wordForward(big: false)
        case "W": return .wordForward(big: true)
        case "b": return .wordBackward(big: false)
        case "B": return .wordBackward(big: true)
        case "e": return .wordEnd(big: false)
        case "E": return .wordEnd(big: true)
        case "0": return .lineStart
        case "^": return .firstNonBlank
        case "$": return .lineEnd
        case "G": return .lastLine
        case ")": return .sentence(forward: true)
        case "(": return .sentence(forward: false)
        case "}": return .paragraph(forward: true)
        case "{": return .paragraph(forward: false)
        case ";": return .findAgain(reversed: false)
        case ",": return .findAgain(reversed: true)
        default:
            // Deliberate fallback: every other key is no motion.
            return nil
        }
    }

    /// The motion a key stands for after `g`.
    ///
    /// - Parameter key: The key.
    /// - Returns: The motion, or `nil`.
    private static func motion(afterG key: String) -> VimMotion? {
        switch key {
        case "g": return .firstLine
        case "j": return .down(withG: true)
        case "k": return .up(withG: true)
        case "e": return .previousWordEnd(big: false)
        case "E": return .previousWordEnd(big: true)
        default:
            // Deliberate fallback: every other key means nothing after g.
            return nil
        }
    }
}
