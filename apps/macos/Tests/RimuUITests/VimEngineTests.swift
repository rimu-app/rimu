import XCTest

@testable import RimuUI

/// Vim's commands on a text: each case is a text with the cursor as `|`, the
/// keys (`␛` Esc, `␍` Return, `␒` Ctrl+R) and the text and cursor after them.
@MainActor
final class VimEngineTests: XCTestCase {
    /// A case: before, keys, after.
    private typealias Case = (before: String, keys: String, after: String)

    /// Try keys on a text.
    ///
    /// - Parameters:
    ///   - marked: The text with the cursor as `|`.
    ///   - keys: The keys.
    ///   - atoms: The parts that count as one character.
    /// - Returns: The text after the keys.
    private func rehearse(_ marked: String, _ keys: String, atoms: [NSRange] = []) -> VimRehearsal {
        let cursor: Int = (marked as NSString).range(of: "|").location
        var rehearsal: VimRehearsal = VimRehearsal(
            marked.replacingOccurrences(of: "|", with: ""), cursor: cursor, atoms: atoms)
        rehearsal.press(
            keys.replacingOccurrences(of: "␛", with: "\u{1B}").replacingOccurrences(of: "␍", with: "\r")
                .replacingOccurrences(of: "␒", with: "\u{12}"))
        return rehearsal
    }

    /// The text with the cursor as `|`.
    ///
    /// - Parameter rehearsal: The text.
    /// - Returns: The marked text.
    private func marked(_ rehearsal: VimRehearsal) -> String {
        (rehearsal.string as NSString).replacingCharacters(in: NSRange(location: rehearsal.engine.cursor, length: 0), with: "|")
    }

    /// Check cases.
    ///
    /// - Parameters:
    ///   - cases: The cases.
    ///   - mode: The mode after each.
    ///   - line: The line of the test.
    private func check(_ cases: [Case], endsIn mode: VimMode = .normal, line: UInt = #line) {
        for (before, keys, after) in cases {
            let result: VimRehearsal = rehearse(before, keys)
            XCTAssertEqual(marked(result), after, "\(keys) on \(before)", line: line)
            XCTAssertEqual(result.engine.mode, mode, "\(keys) on \(before)", line: line)
            XCTAssertEqual(result.engine.pendingKeys, "", "\(keys) on \(before)", line: line)
        }
    }

    /// Moves by characters, words and in the line.
    func testMotionsInALine() {
        check([
            ("one |two", "h", "one| two"), ("|one", "h", "|one"), ("on|e", "l", "on|e"), ("|one two", "3l", "one| two"),
            ("|one two", "w", "one |two"), ("|it's ok", "w", "it|'s ok"), ("|it's ok", "W", "it's |ok"), ("|a\n\nb", "w", "a\n|\nb"),
            ("one tw|o", "b", "one |two"), ("it's|", "B", "|it's"), ("|one two", "e", "on|e two"), ("|one two", "2e", "one tw|o"),
            ("|it's ok", "E", "it'|s ok"), ("one |two", "ge", "on|e two"), ("a it's |b", "gE", "a it'|s b"), ("one two|", "ge", "on|e two"),
            ("  on|e", "0", "|  one"), ("  on|e", "^", "  |one"), ("|one\ntwo", "$", "on|e\ntwo"), ("|one\ntwo", "2$", "one\ntw|o"),
        ])
    }

    /// Moves to other lines, sentences and paragraphs.
    func testMotionsInTheText() {
        check([
            ("one\ntw|o\nthree", "j", "one\ntwo\nth|ree"), ("one\ntw|o", "k", "on|e\ntwo"), ("on|e\n\nthree", "jj", "one\n\nth|ree"),
            ("|one\ntwo long", "$j", "one\ntwo lon|g"), ("a\nb\nc|", "gg", "|a\nb\nc"), ("|a\nb\n  c", "G", "a\nb\n  |c"),
            ("|a\nb\nc", "2G", "a\n|b\nc"), ("|a\nb\nc", "2gg", "a\n|b\nc"), ("|One. Two! Three", ")", "One. |Two! Three"),
            ("|One. Two! Three", "2)", "One. Two! |Three"), ("One. T|wo", "((", "|One. Two"), ("|a\nb\n\nc", "}", "a\nb\n|\nc"),
            ("a\n\nb\n|c", "{", "a\n|\nb\nc"), ("|a\n\nb", "2}", "a\n\n|b"),
        ])
    }

    /// `f`, `t` and their repetition.
    func testFind() {
        check([
            ("|banana", "fn", "ba|nana"), ("|banana", "2fn", "bana|na"), ("|banana", "tn", "b|anana"), ("|banana", "tn;", "ban|ana"),
            ("banan|a", "Fa", "ban|ana"), ("banan|a", "Tb", "b|anana"), ("|banana", "fn;", "bana|na"), ("|banana", "fn;,", "ba|nana"),
            ("|banana", "fx", "|banana"), ("|a\nb", "fb", "|a\nb"), ("|x (y)", "f(", "x |(y)"), ("|banana", "dfn", "|ana"),
            ("|banana", "dtn;", "n|ana"),
        ])
    }

    /// Operators with motions.
    func testOperators() {
        check([
            ("|one two three", "dw", "|two three"), ("|one two three", "2dw", "|three"), ("|one two three", "d2w", "|three"),
            ("one |two\nx", "dw", "one| \nx"), ("one t|wo", "db", "one |wo"), ("|one two", "de", "| two"), ("one two| three", "d0", "| three"),
            ("one |two three", "D", "one| "), ("one |two\nx", "d$", "one| \nx"), ("a\n|b\nc", "dd", "a\n|c"), ("a\n|b", "dd", "|a"),
            ("|a\nb\nc", "2dd", "|c"), ("|a\nb\nc", "dj", "|c"), ("a\nb\n|c", "dk", "|a"), ("a\n|b\nc", "dG", "|a"), ("a\n|b\nc", "dgg", "|c"),
            ("|a\nb\n\nc", "d}", "|\nc"), ("|One. Two.", "d)", "|Two."), ("|one", "dd", "|"), ("|", "dd", "|"),
            ("|one two", "cwx␛", "|x two"), ("|one two", "ccx␛", "|x"), ("a\n|b\nc", "ccx␛", "a\n|x\nc"), ("one |two", "Cx␛", "one |x"),
            ("o|ne", "x", "o|e"), ("o|ne", "9x", "|o"), ("on|e", "X", "o|e"), ("|one", "sx␛", "|xne"), ("o|ne\nb", "Sx␛", "|x\nb"),
            ("|one", "yy", "|one"), ("o|ne two", "yb", "|one two"), ("|abc", "dx", "|abc"), ("|abc", "dl", "|bc"),
        ])
    }

    /// Text objects.
    func testObjects() {
        check([
            ("one t|wo three", "diw", "one | three"), ("one t|wo three", "daw", "one |three"), ("one t|wo", "daw", "on|e"),
            ("a it|'s b", "daW", "a |b"), ("|One. Two. Three", "das", "|Two. Three"), ("One. T|wo. Three", "dis", "One. | Three"),
            ("a\nb|\n\nc", "dip", "|\nc"), ("a\nb|\n\nc", "dap", "|c"), ("say \"h|i you\"", "di\"", "say \"|\""), ("say 'h|i' x", "da'", "say |x"),
            ("f(a|, b)", "di(", "f(|)"), ("f(a|, b)", "dab", "|f"), ("[x|]", "ci[y␛", "[|y]"), ("{a (b|) c}", "di{", "{|}"),
            ("<a|>", "di<", "<|>"), ("(a (b|))", "d2i(", "(|)"), ("one t|wo", "ciwx␛", "one |x"), ("|(a)", "dip", "|"),
        ])
    }

    /// Going to Insert and back.
    func testInsertion() {
        check([
            ("o|ne", "ix␛", "o|xne"), ("o|ne", "ax␛", "on|xe"), ("  o|ne", "Ix␛", "  |xone"), ("|one\nb", "Ax␛", "one|x\nb"),
            ("|a\nb", "ox␛", "a\n|x\nb"), ("a\n|b", "Ox␛", "a\n|x\nb"), ("|a", "ox␛", "a\n|x"), ("|", "ix␛", "|x"), ("|", "ax␛", "|x"),
            ("|a", "3ix␛", "xx|xa"), ("|a", "2ox␛", "a\nx\n|x"), ("|a", "2Ox␛", "x\n|x\na"), ("a|b", "i␛", "|ab"), ("a\n|b", "i␛", "a\n|b"),
            ("|a", "ix␍y␛", "x\n|ya"),
        ])
        check([("|one", "i", "|one"), ("|one", "a", "o|ne"), ("|one", "A", "one|"), ("|a\nb", "o", "a\n|\nb")], endsIn: .insert)
    }

    /// Copying and pasting: `y` also goes to the clipboard, `d` does not.
    func testCopyAndPaste() {
        check([
            ("|one two", "ywP", "one| one two"), ("|abc", "xp", "b|ac"), ("|a\nb", "yyp", "a\n|a\nb"), ("a\n|b", "yyp", "a\nb\n|b"),
            ("a\n|b", "yyP", "a\n|b\nb"), ("|a\nb", "ddp", "b\n|a"), ("|ab", "x3p", "baa|a"), ("|a b", "yw$p", "a ba| "),
            ("|one two", "yiwwviwp", "one on|e"), ("|one two", "yiwwviwp0P", "tw|oone one"), ("|one two", "yiwwviwP0P", "on|eone one"),
            ("|a\nb\nc", "2yyGp", "a\nb\nc\n|a\nb"), ("|abc", "p", "|abc"),
        ])
        XCTAssertEqual(rehearse("|one two", "yw").clipboard, "one ")
        XCTAssertEqual(rehearse("|a\nb", "yy").clipboard, "a\n")
        XCTAssertNil(rehearse("|one two", "dw").clipboard)
        XCTAssertNil(rehearse("|one two", "cwx␛").clipboard)
        XCTAssertEqual(rehearse("|one two", "dw").register, VimRegisterContent(text: "one ", isLinewise: false))
        XCTAssertEqual(rehearse("a\n|b", "dd").register, VimRegisterContent(text: "b\n", isLinewise: true))
    }

    /// `r`, `~` and `J`.
    func testAlterations() {
        check([
            ("|abc", "rx", "|xbc"), ("|abc", "2rx", "x|xc"), ("|abc", "4rx", "|abc"), ("a| b", "r␍", "a\n|b"), ("|aBc", "3~", "Ab|C"),
            ("|aB", "~", "A|B"), ("|a\n  b", "J", "a| b"), ("|a\nb\nc", "3J", "a b| c"), ("a|", "J", "|a"), ("|a\n)", "J", "a|)"),
            ("|abc d", "vlrx", "|xxc d"), ("|ab\ncd", "Vj~", "|AB\nCD"), ("|a\nb\nc", "VjJ", "a| b\nc"), ("|abc", "r␛", "|abc"),
        ])
    }

    /// The visual modes.
    func testVisual() {
        check([
            ("|one two", "ved", "| two"), ("|one two", "wvhd", "one|wo"),
            ("|a\nb\nc", "Vjd", "|c"), ("|a\nb\nc", "Vcx␛", "|x\nb\nc"), ("|one two", "vecx␛", "|x two"), ("|one two", "vey", "|one two"),
            ("one |two", "vlohd", "one|o"), ("|a\nb", "vD", "|b"), ("|one", "v␛", "|one"), ("|one", "vv", "|one"), ("|one", "VV", "|one"),
            ("o|ne two", "viwd", "| two"), ("o|ne two", "vawd", "|two"), ("|a\n\nb", "vipd", "|\nb"), ("(a|b)", "vi(d", "(|)"),
        ])
        check([("|one", "vq", "|one"), ("|one two", "vw", "one |two"), ("|one", "Vv", "|one")], endsIn: .visual)
        check([("|one", "vV", "|one"), ("|a\n\nb", "vip", "|a\n\nb")], endsIn: .visualLine)
    }

    /// `.` makes the last change again.
    func testRepeat() {
        check([
            ("|one two three", "dw.", "|three"), ("|one two three", "dw2.", "|"), ("|a\nb\nc", "dd.", "|c"), ("|abcd", "x..", "|d"),
            ("|one two", "ciwx␛w.", "x |x"), ("|a\nb", "Ax␛j.", "ax\nb|x"), ("|a", "ox␛.", "a\nx\n|x"), ("|a", "ix␛2.", "x|xxa"),
            ("|abcdef", "vld.", "|ef"), ("|a\nb\nc\nd", "Vjd.", "|"), ("|abc", "rxl.", "x|xc"), ("|ab", "xp.", "ba|a"), ("|abc", ".", "|abc"),
        ])
        // With fewer lines left than were selected it goes back from the cursor.
        let text: String = "|ab\nbc\nhello world"
        check([
            (text, "vjdj$.", "c\n|"), (text, "vjdj4l.", "c\n| world"), (text, "vj~G$.", "AB\nBc\n|HELLO WORLD"),
            (text, "vjlrxG$.", "xx\nxx\nh|xxxxxxxxxx"),
        ])
    }

    /// Unfinished and unknown commands do nothing, and nothing is typed.
    func testUnknownKeysDoNothing() {
        for key in ["q", "Q", "m", "z", "Z", ":", "/", "?", "&", "@", "\"", "'", "*", "#", "%", "+", "-", "_", "=", "!", " ", "\t", "é", "[", "]", "<", ">", "H", "K", "L", "M", "N", "R", "U", "n", "\u{7F}"] {
            check([("o|ne two", key, "o|ne two"), ("o|ne two", "d" + key, "o|ne two"), ("o|ne two", "g" + key, "o|ne two")])
        }
        check([("o|ne", "␍", "o|ne"), ("o|ne", "2d␛", "o|ne"), ("o|ne two", "d␛w", "one |two"), ("|one", "dy", "|one")])
        let pending: VimRehearsal = rehearse("|one", "2d")
        XCTAssertEqual(pending.engine.pendingKeys, "2d")
        XCTAssertTrue(pending.engine.usesEscape)
        XCTAssertFalse(rehearse("|one", "").engine.usesEscape)
        XCTAssertTrue(rehearse("|one", "v").engine.usesEscape)
        XCTAssertTrue(rehearse("|one", "i").engine.usesEscape)
    }

    /// Undo and redo are the view's.
    func testHistory() {
        XCTAssertEqual(rehearse("|one", "u").history, .undo(1))
        XCTAssertEqual(rehearse("|one", "3u").history, .undo(3))
        XCTAssertEqual(rehearse("|one", "2␒").history, .redo(2))
        XCTAssertNil(rehearse("|one", "vu").history)
    }

    /// Letters of other scripts make words, and no character is split.
    func testOtherScripts() {
        check([
            ("|привет мир", "w", "привет |мир"), ("|привет мир", "dw", "|мир"), ("привет м|ир", "daw", "приве|т"), ("|Привет. Мир", ")", "Привет. |Мир"),
            ("|👍🏽 ok", "x", "| ok"), ("|👩‍👩‍👧b", "l", "👩‍👩‍👧|b"), ("a👍🏽|", "h", "|a👍🏽"), ("|👍🏽a", "rx", "|xa"), ("|e\u{301}a", "x", "|a"),
            ("|a👍🏽", "f👍🏽", "a|👍🏽"), ("|👍🏽🎉", "xp", "🎉|👍🏽"), ("|привет", "~", "П|ривет"), ("|日本語 です", "w", "日本語 |です"),
            ("|a\r\nb", "j", "a\r\n|b"), ("|a\r\nb", "J", "a| b"),
        ])
    }

    /// An image counts as one character everywhere.
    func testImages() {
        // A stray combining mark after an image or a line break is a character of its own.
        check([("|a\r\n\u{0301}", "j", "a\r\n|\u{0301}")])
        let stray: VimRehearsal = rehearse("|![a](c:1)\u{FE0F}b", "l", atoms: [NSRange(location: 0, length: 9)])
        XCTAssertEqual(marked(stray), "![a](c:1)|\u{FE0F}b")
        // "ab ![x](cid:1) cd"
        let image: NSRange = NSRange(location: 3, length: 11)
        let text: String = "|ab ![x](cid:1) cd"
        XCTAssertEqual(marked(rehearse(text, "w", atoms: [image])), "ab |![x](cid:1) cd")
        XCTAssertEqual(marked(rehearse(text, "wl", atoms: [image])), "ab ![x](cid:1)| cd")
        XCTAssertEqual(marked(rehearse(text, "ww", atoms: [image])), "ab ![x](cid:1) |cd")
        XCTAssertEqual(marked(rehearse(text, "$bh", atoms: [image])), "ab ![x](cid:1)| cd")
        XCTAssertEqual(rehearse(text, "wx", atoms: [image]).string, "ab  cd")
        XCTAssertEqual(rehearse(text, "wvd", atoms: [image]).string, "ab  cd")
        XCTAssertEqual(rehearse(text, "wx", atoms: [image]).register?.text, "![x](cid:1)")
        XCTAssertEqual(marked(rehearse(text, "fx", atoms: [image])), text, "nothing inside it is found")
        XCTAssertEqual(rehearse(text, "w~", atoms: [image]).string, "ab ![x](cid:1) cd")
    }

    /// Keys whose letter is found by position still find and replace with the character they type.
    func testTypedCharacters() {
        var rehearsal: VimRehearsal = VimRehearsal("abв", cursor: 0)
        rehearsal.press(.character("f", typed: "а"))
        rehearsal.press(.character("d", typed: "в"))
        XCTAssertEqual(marked(rehearsal), "ab|в")
        rehearsal.press(.character("r", typed: "к"))
        rehearsal.press(.character("l", typed: "д"))
        XCTAssertEqual(rehearsal.string, "abд")
    }

    /// A selection made with the mouse is a visual one; a click keeps the mode.
    func testSelectionFromOutside() {
        let text: VimText = VimText("one two")
        var engine: VimEngine = VimEngine()
        engine.select(NSRange(location: 1, length: 3), in: text)
        XCTAssertEqual(engine.mode, .insert)
        engine.rest(at: 0, in: text)
        engine.select(NSRange(location: 4, length: 3), in: text)
        XCTAssertEqual(engine.mode, .visual)
        XCTAssertEqual(engine.selection(in: text), NSRange(location: 4, length: 3))
        engine.select(NSRange(location: 7, length: 0), in: text)
        XCTAssertEqual(engine.mode, .normal)
        XCTAssertEqual(engine.cursor, 6, "the cursor stands on a character")
    }

    /// Large counts end in time and put in no more than the limit.
    func testLargeCounts() {
        XCTAssertEqual(marked(rehearse("|a b", "99999999999999999999l")), "a |b")
        XCTAssertLessThanOrEqual(
            rehearse("|" + String(repeating: "x", count: 5000), "yy9999p").string.utf16.count, VimEngine.largestInsertion + 10_000)
    }
}
