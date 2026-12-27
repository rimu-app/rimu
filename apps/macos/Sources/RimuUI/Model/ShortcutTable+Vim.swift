import Foundation

// The keys of Vim mode in the shortcut table (Figma "Vim mode"), each with
// what it does to a short text as its check.

extension ShortcutTable {
    /// The groups of a preset, with Vim mode's keys at the end while it is on.
    ///
    /// - Parameters:
    ///   - preset: The preset.
    ///   - vim: Whether Vim mode is on.
    /// - Returns: The groups.
    public static func groups(for preset: KeymapPreset, vim: Bool) -> [ShortcutGroup] {
        groups(for: preset) + (vim ? [vimGroup] : [])
    }

    /// Vim mode's keys, the same with every preset.
    static let vimGroup: ShortcutGroup = ShortcutGroup(title: "Vim, in the text of a message", rows: [
        row("Normal mode", ["Esc"], [.vim(keys: "ix\u{1B}", before: "o|ne", after: "o|xne")]),
        row("Insert before / after the cursor", ["i", "a"], [
            .vim(keys: "i", before: "o|ne", after: "o|ne", mode: .insert), .vim(keys: "a", before: "o|ne", after: "on|e", mode: .insert),
        ]),
        row("Insert at the start / end of the line", ["⇧ I", "⇧ A"], [
            .vim(keys: "I", before: "o|ne", after: "|one", mode: .insert), .vim(keys: "A", before: "o|ne", after: "one|", mode: .insert),
        ]),
        row("New line below / above", ["o", "⇧ O"], [
            .vim(keys: "o", before: "o|ne", after: "one\n|", mode: .insert), .vim(keys: "O", before: "o|ne", after: "|\none", mode: .insert),
        ]),
        row("Left / down / up / right", ["h", "j", "k", "l"], [
            .vim(keys: "h", before: "o|ne", after: "|one"), .vim(keys: "j", before: "|a\nb", after: "a\n|b"),
            .vim(keys: "k", before: "a\n|b", after: "|a\nb"), .vim(keys: "l", before: "o|ne", after: "on|e"),
        ]),
        row("Next / previous / end of word", ["w", "b", "e"], [
            .vim(keys: "w", before: "|one two", after: "one |two"), .vim(keys: "b", before: "one |two", after: "|one two"),
            .vim(keys: "e", before: "|one two", after: "on|e two"),
        ]),
        row("Start / end of the line", ["0", "$"], [
            .vim(keys: "0", before: "o|ne", after: "|one"), .vim(keys: "$", before: "o|ne", after: "on|e"),
        ]),
        row("Previous / next sentence, paragraph", ["(", ")", "{", "}"], [
            .vim(keys: "(", before: "A. |B. C.", after: "|A. B. C."), .vim(keys: ")", before: "|A. B. C.", after: "A. |B. C."),
            .vim(keys: "{", before: "a\n\n|b", after: "a\n|\nb"), .vim(keys: "}", before: "|a\n\nb", after: "a\n|\nb"),
        ]),
        row("Start / end of the message", ["g g", "⇧ G"], [
            .vim(keys: "gg", before: "a\nb\n|c", after: "|a\nb\nc"), .vim(keys: "G", before: "|a\nb\nc", after: "a\nb\n|c"),
        ]),
        row("Go to a character in the line, again", ["f", "t", ";"], [
            .vim(keys: "fn", before: "|banana", after: "ba|nana"), .vim(keys: "tn", before: "|banana", after: "b|anana"),
            .vim(keys: "fn;", before: "|banana", after: "bana|na"),
        ]),
        row("Delete / change / copy", ["d", "c", "y"], [
            .vim(keys: "dw", before: "|one two", after: "|two"), .vim(keys: "cw", before: "|one two", after: "| two", mode: .insert),
            .vim(keys: "ywP", before: "|one two", after: "one| one two"),
        ]),
        row("… a word / sentence / paragraph", ["i w", "i s", "i p"], [
            .vim(keys: "diw", before: "o|ne two", after: "| two"), .vim(keys: "dis", before: "O|ne. Two.", after: "| Two."),
            .vim(keys: "dip", before: "o|ne\ntwo\n\nx", after: "|\nx"),
        ]),
        row("Paste after / before", ["p", "⇧ P"], [
            .vim(keys: "xp", before: "|abc", after: "b|ac"), .vim(keys: "xP", before: "|abc", after: "|abc"),
        ]),
        row("Select characters / lines", ["v", "⇧ V"], [
            .vim(keys: "v", before: "o|ne", after: "o|ne", mode: .visual), .vim(keys: "V", before: "o|ne", after: "o|ne", mode: .visualLine),
        ]),
        row("Undo / redo", ["u", "⌃ R"], [.vimHistory(keys: "u", isRedo: false), .vimHistory(keys: "\u{12}", isRedo: true)]),
        row("Repeat the last change", ["."], [.vim(keys: "x.", before: "|abc", after: "|c")]),
    ])

    /// A row.
    ///
    /// - Parameters:
    ///   - label: What the keys do.
    ///   - keys: The key caps.
    ///   - checks: The bindings behind them.
    /// - Returns: The row.
    private static func row(_ label: String, _ keys: [String], _ checks: [ShortcutCheck]) -> ShortcutRow {
        ShortcutRow(label: label, keys: keys, checks: checks)
    }

    /// Whether Vim's keys do to a text what a row says.
    ///
    /// - Parameters:
    ///   - keys: The keys.
    ///   - before: The text with the cursor as `|`.
    ///   - after: The same after the keys.
    ///   - mode: The mode after the keys.
    /// - Returns: `true` when the engine does that.
    @MainActor
    static func vimHolds(keys: String, before: String, after: String, mode: VimMode) -> Bool {
        var rehearsal: VimRehearsal = VimRehearsal(
            before.replacingOccurrences(of: "|", with: ""), cursor: (before as NSString).range(of: "|").location)
        rehearsal.press(keys)
        let result: String = (rehearsal.string as NSString).replacingCharacters(
            in: NSRange(location: rehearsal.engine.cursor, length: 0), with: "|")
        return result == after && rehearsal.engine.mode == mode
    }

    /// Whether keys of Vim ask for an undo or a redo.
    ///
    /// - Parameters:
    ///   - keys: The keys.
    ///   - isRedo: Whether it is the redo.
    /// - Returns: `true` when the engine does.
    @MainActor
    static func vimHistoryHolds(keys: String, isRedo: Bool) -> Bool {
        var rehearsal: VimRehearsal = VimRehearsal("one", cursor: 0)
        rehearsal.press(keys)
        return rehearsal.history == (isRedo ? .redo(1) : .undo(1))
    }
}
