import Foundation

/// A text to try Vim's keys on without a view: for the checks of the shortcut
/// table and for tests. Undo is only noted, as it is the view's.
@MainActor
struct VimRehearsal {
    /// The engine.
    var engine: VimEngine = VimEngine()
    /// The text.
    private(set) var string: String
    /// The parts that count as one character.
    let atoms: [NSRange]
    /// What `p` puts in.
    var register: VimRegisterContent?
    /// What was copied to the clipboard last.
    private(set) var clipboard: String?
    /// The undo step asked for last.
    private(set) var history: VimHistoryStep?

    /// A text in Normal mode.
    ///
    /// - Parameters:
    ///   - string: The text.
    ///   - cursor: Where the cursor is.
    ///   - atoms: The parts that count as one character; they stand only as long as nothing before them changes.
    init(_ string: String, cursor: Int, atoms: [NSRange] = []) {
        self.string = string
        self.atoms = atoms
        engine.rest(at: cursor, in: VimText(string, atoms: atoms))
    }

    /// Press keys, each a character that means and types the same.
    ///
    /// - Parameter keys: The characters; U+001B is Esc, U+000D Return and U+0012 Ctrl+R.
    mutating func press(_ keys: String) {
        for character in keys {
            switch character {
            case "\u{1B}":
                press(.escape)
            case "\r":
                press(.enter)
            case "\u{12}":
                press(.control("r"))
            default:
                // Deliberate fallback: every other character stands for its own key.
                press(.character(String(character), typed: String(character)))
            }
        }
    }

    /// Press a key.
    ///
    /// - Parameter key: The key.
    mutating func press(_ key: VimKey) {
        let text: VimText = VimText(string, atoms: atoms)
        let context: VimContext = VimContext(
            text: text, selection: engine.selection(in: text), register: register, view: VimPlainView(text: text))
        let response: VimResponse = engine.handle(key, in: context)
        if !response.isUsed, engine.mode == .insert {
            type(key)
            return
        }
        if let edit = response.edit {
            string = (string as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        register = response.register ?? register
        clipboard = response.copiesToClipboard ? response.register?.text : clipboard
        history = response.history ?? history
        engine.settle(in: VimText(string, atoms: atoms))
    }

    /// Type a key at the cursor.
    ///
    /// - Parameter key: The key; one that types nothing is left out.
    private mutating func type(_ key: VimKey) {
        let typed: String
        switch key {
        case .character(_, let character):
            typed = character
        case .enter:
            typed = "\n"
        case .control, .escape, .left, .right, .up, .down:
            return
        }
        let range: NSRange = NSRange(location: engine.cursor, length: 0)
        string = (string as NSString).replacingCharacters(in: range, with: typed)
        engine.noteTyping(replacing: range, with: typed.utf16.count)
        engine.move(to: range.location + typed.utf16.count)
    }
}
