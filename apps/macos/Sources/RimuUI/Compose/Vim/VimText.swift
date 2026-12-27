import Foundation

/// A line of the text: what is between two line breaks. One that is too long
/// for the window is still one line here.
struct VimLine: Equatable {
    /// Where it starts.
    let start: Int
    /// Where its content ends: at its line break, or at the end of the text.
    let end: Int
    /// Where the next line starts, or the end of the text for the last line.
    let next: Int

    /// Whether there is nothing in it.
    var isEmpty: Bool {
        start == end
    }
}

/// What a character is for the word motions: a word is a run of characters of
/// one kind other than `blank`.
enum VimCharacterKind: Equatable {
    /// White space, a line break or the end of the text.
    case blank
    /// A letter, a digit or `_`, of any alphabet.
    case word
    /// A sign.
    case punctuation
    /// An emoji.
    case emoji
    /// A script written without spaces, by its first code point: a change of
    /// script ends a word there.
    case script(UInt32)
    /// An atomic range, by where it starts: always a word of its own.
    case atom(Int)
}

/// The text the Vim engine works on, in UTF-16 offsets.
///
/// Every step is a whole character as the reader sees it: an emoji, a letter
/// with its marks, a line break, or an atomic range (an image chip).
struct VimText {
    /// The text.
    let string: NSString
    /// The ranges that count as one character, in text order.
    let atoms: [NSRange]
    /// The lines; never empty, and with an empty last one after a line break at the end.
    let lines: [VimLine]
    /// The UTF-16 units, for quick access.
    private let units: [unichar]

    /// Read a text.
    ///
    /// - Parameters:
    ///   - string: The text.
    ///   - atoms: The ranges that count as one character, in text order.
    init(_ string: String, atoms: [NSRange] = []) {
        let text: NSString = string as NSString
        var units: [unichar] = [unichar](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        self.string = text
        self.atoms = atoms
        self.units = units
        var lines: [VimLine] = []
        var start: Int = 0
        var index: Int = 0
        while index < units.count {
            guard Self.isBreak(units[index]) else {
                index += 1
                continue
            }
            let isPair: Bool = units[index] == 0x0D && index + 1 < units.count && units[index + 1] == 0x0A
            let next: Int = index + (isPair ? 2 : 1)
            lines.append(VimLine(start: start, end: index, next: next))
            start = next
            index = next
        }
        lines.append(VimLine(start: start, end: units.count, next: units.count))
        self.lines = lines
    }

    /// The length in UTF-16 units.
    var length: Int {
        units.count
    }

    /// Whether a unit ends a line.
    ///
    /// - Parameter unit: The UTF-16 unit.
    /// - Returns: `true` for a line feed, a carriage return and the Unicode separators.
    private static func isBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
    }

    // MARK: Characters

    /// The atomic range that holds an offset.
    ///
    /// - Parameter index: The offset.
    /// - Returns: The range, or `nil`.
    private func atom(at index: Int) -> NSRange? {
        atoms.first { NSLocationInRange(index, $0) }
    }

    /// The character that holds an offset, which is in no atomic range and at
    /// no line break. A combining mark right after one of these is a
    /// character of its own.
    ///
    /// - Parameter index: The offset.
    /// - Returns: The range.
    private func composedCharacter(at index: Int) -> NSRange {
        let range: NSRange = string.rangeOfComposedCharacterSequence(at: index)
        var start: Int = range.location
        while start < index, Self.isBreak(units[start]) {
            start += 1
        }
        if let atom = atom(at: start) {
            start = NSMaxRange(atom)
        }
        return NSRange(location: start, length: NSMaxRange(range) - start)
    }

    /// Where the character after the one at an offset starts.
    ///
    /// - Parameter index: The offset of a character.
    /// - Returns: The next offset, at most `length`.
    func next(_ index: Int) -> Int {
        guard index < length else {
            return length
        }
        if let atom = atom(at: index) {
            return NSMaxRange(atom)
        }
        if Self.isBreak(units[index]) {
            return units[index] == 0x0D && index + 1 < length && units[index + 1] == 0x0A ? index + 2 : index + 1
        }
        return max(NSMaxRange(composedCharacter(at: index)), index + 1)
    }

    /// Where the character before an offset starts.
    ///
    /// - Parameter index: The offset.
    /// - Returns: The previous offset, at least 0.
    func previous(_ index: Int) -> Int {
        guard index > 0 else {
            return 0
        }
        let last: Int = index - 1
        if let atom = atom(at: last) {
            return atom.location
        }
        if Self.isBreak(units[last]) {
            return units[last] == 0x0A && last > 0 && units[last - 1] == 0x0D ? last - 1 : last
        }
        return composedCharacter(at: last).location
    }

    /// The start of the character an offset is in.
    ///
    /// - Parameter index: Any offset, also one outside the text.
    /// - Returns: The offset of a character, or `length`.
    func snapped(_ index: Int) -> Int {
        guard index > 0 else {
            return 0
        }
        guard index < length else {
            return length
        }
        if let atom = atom(at: index) {
            return atom.location
        }
        if units[index] == 0x0A, units[index - 1] == 0x0D {
            return index - 1
        }
        return Self.isBreak(units[index]) ? index : composedCharacter(at: index).location
    }

    /// Move a number of characters forwards, staying in a range.
    ///
    /// - Parameters:
    ///   - index: Where to start.
    ///   - count: How many characters.
    ///   - end: Where to stop at the latest.
    /// - Returns: The offset, and how many characters were passed.
    func advance(_ index: Int, by count: Int, upTo end: Int) -> (index: Int, count: Int) {
        var position: Int = index
        var passed: Int = 0
        while passed < count, position < end {
            position = next(position)
            passed += 1
        }
        return (position, passed)
    }

    /// A character as text.
    ///
    /// - Parameter index: Its offset.
    /// - Returns: The character; empty at the end of the text.
    func character(at index: Int) -> String {
        index < length ? substring(index, next(index)) : ""
    }

    /// The text between two offsets.
    ///
    /// - Parameters:
    ///   - start: The first offset.
    ///   - end: The offset after the last one.
    /// - Returns: The text.
    func substring(_ start: Int, _ end: Int) -> String {
        string.substring(with: NSRange(location: start, length: max(end - start, 0)))
    }

    /// The first UTF-16 unit of a character that is no line break, atom or end of a line.
    ///
    /// - Parameter index: The offset.
    /// - Returns: The unit, or `nil`.
    func sign(at index: Int) -> unichar? {
        guard index >= 0, index < length, !Self.isBreak(units[index]), atom(at: index) == nil else {
            return nil
        }
        return units[index]
    }

    /// What a character is for the word motions.
    ///
    /// - Parameters:
    ///   - index: Its offset.
    ///   - big: Whether everything between white space is one word (`W`, `B`, `E`).
    /// - Returns: The kind; `blank` at the end of a line or of the text.
    func kind(at index: Int, big: Bool) -> VimCharacterKind {
        guard index < length, !Self.isBreak(units[index]) else {
            return .blank
        }
        if let atom = atom(at: index) {
            return big ? .word : .atom(atom.location)
        }
        guard let scalar = string.substring(with: string.rangeOfComposedCharacterSequence(at: index)).unicodeScalars.first else {
            return .blank
        }
        if scalar.properties.isWhitespace {
            return .blank
        }
        return big ? .word : Self.kind(of: scalar)
    }

    /// The kind of a character that is not white space.
    ///
    /// - Parameter scalar: Its first Unicode scalar.
    /// - Returns: The kind.
    private static func kind(of scalar: Unicode.Scalar) -> VimCharacterKind {
        switch scalar.value {
        case 0x3040...0x309F:
            return .script(0x3040)
        case 0x30A0...0x30FF, 0xFF66...0xFF9D:
            return .script(0x30A0)
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF:
            return .script(0x4E00)
        default:
            // Every other script is written with spaces between the words.
            break
        }
        if scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_" {
            return .word
        }
        return scalar.properties.isEmojiPresentation || scalar.value >= 0x1F000 ? .emoji : .punctuation
    }

    // MARK: Lines

    /// The number of the line an offset is in.
    ///
    /// - Parameter index: The offset.
    /// - Returns: The line's index in `lines`.
    func lineNumber(at index: Int) -> Int {
        var low: Int = 0
        var high: Int = lines.count - 1
        while low < high {
            let middle: Int = (low + high + 1) / 2
            if lines[middle].start <= index {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    /// The line an offset is in.
    ///
    /// - Parameter index: The offset.
    /// - Returns: The line.
    func line(at index: Int) -> VimLine {
        lines[lineNumber(at: index)]
    }

    /// Whether an offset is at the start of a line.
    ///
    /// - Parameter index: The offset.
    /// - Returns: `true` right after a line break and at the start of the text.
    func isLineStart(_ index: Int) -> Bool {
        index == 0 || (index <= length && Self.isBreak(units[index - 1]))
    }

    /// Whether an offset is after the last character of its line.
    ///
    /// - Parameter index: The offset.
    /// - Returns: `true` at a line break and at the end of the text.
    func isLineEnd(_ index: Int) -> Bool {
        index >= length || Self.isBreak(units[index])
    }

    /// Whether an offset is on an empty line.
    ///
    /// - Parameter index: The offset.
    /// - Returns: `true` when nothing is before or after it in its line.
    func isEmptyLine(_ index: Int) -> Bool {
        isLineStart(index) && isLineEnd(index)
    }

    /// Whether a line holds white space only, or nothing.
    ///
    /// - Parameter line: The line.
    /// - Returns: `true` when nothing in it can be seen.
    func isBlank(_ line: VimLine) -> Bool {
        firstNonBlank(line) == line.end
    }

    /// Where the first character of a line that is not white space is.
    ///
    /// - Parameter line: The line.
    /// - Returns: Its offset, or the line's end.
    func firstNonBlank(_ line: VimLine) -> Int {
        var index: Int = line.start
        while index < line.end, kind(at: index, big: true) == .blank {
            index = next(index)
        }
        return index
    }

    /// Where the cursor may stand in Normal mode: on a character, never after
    /// the last one of a line that has any.
    ///
    /// - Parameter index: Where it would stand.
    /// - Returns: The nearest place it may stand.
    func cursorPosition(_ index: Int) -> Int {
        let position: Int = snapped(index)
        return isLineEnd(position) && !isLineStart(position) ? previous(position) : position
    }
}
