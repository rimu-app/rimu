import AppKit
import Carbon
import SwiftUI
import XCTest

@testable import RimuUI

/// Vim mode in the real message editor: keys as they arrive, undo, the
/// clipboard, input methods and changes from outside.
@MainActor
final class VimEditorTests: XCTestCase {
    /// The editor wired to a draft, with Vim mode as asked.
    struct Host: View {
        /// The draft.
        let model: ComposeModel
        /// The switch.
        let settings: KeymapSettings
        /// Whether the text is styled, as in the compose window.
        var stylesMarkdown: Bool = true

        /// The editor.
        var body: some View {
            MarkdownEditor(
                text: model.draft.markdown, focusAtStart: false, insertion: model.nextInsertion,
                onInsertionHandled: { model.insertionHandled($0) }, stylesMarkdown: stylesMarkdown,
                formatRequest: model.formatRequest, inlineImage: { model.inlineImageChip(cid: $0) },
                onPasteImage: { model.addInlineImage($0) },
                onInlineImagesUndo: { cids, present in model.setInlineImages(cids: cids, present: present) },
                images: model,
                acceptsEdits: { model.acceptsEdits }, vim: settings.usesVimMode ? model.vim : nil,
                onChange: { model.setMarkdown($0) }
            )
            .frame(width: 400, height: 300)
        }
    }

    /// An editor in a window.
    @MainActor
    struct Editor {
        /// The draft.
        let model: ComposeModel
        /// The switch.
        let settings: KeymapSettings
        /// The window.
        let window: NSWindow
        /// The text view.
        let textView: MarkdownEditor.MarkdownTextView
        /// Where copied text goes.
        let clipboard: NSPasteboard

        /// Press keys as typed ones arrive: `␛` is Esc, `␍` Return, `␒` Ctrl+R.
        ///
        /// - Parameter keys: The keys.
        func press(_ keys: String) throws {
            for key in keys {
                switch key {
                case "␛":
                    try press("\u{1B}", keyCode: kVK_Escape, modifiers: [])
                case "␍":
                    try press("\r", keyCode: kVK_Return, modifiers: [])
                case "␒":
                    try press("r", modifiers: .control)
                default:
                    // Deliberate fallback: every other character is a key that types it.
                    let position: ShortcutCharacters.Press? = Self.position(of: String(key))
                    try press(String(key), modifiers: position?.shift ?? key.isUppercase ? .shift : [])
                }
            }
        }

        /// Press one key with modifiers, as the window hands it to its first responder.
        ///
        /// - Parameters:
        ///   - key: What it types.
        ///   - keyCode: Its key code; `nil` for that of the U.S. layout.
        ///   - modifiers: The modifiers.
        func press(_ key: String, keyCode: Int? = nil, modifiers: NSEvent.ModifierFlags) throws {
            let code: Int = keyCode ?? Self.position(of: key).map { Int($0.keyCode) } ?? kVK_ANSI_E
            window.firstResponder?.keyDown(with: try VimEditorTests.event(key, keyCode: code, modifiers: modifiers, in: window))
        }

        /// Where a character is in the U.S. layout. Under a layout of another
        /// script, which the Mac may be set to while the tests run, signs go by it.
        ///
        /// - Parameter key: The character.
        /// - Returns: Its key with or without Shift; `nil` when that layout does not have it.
        private static func position(of key: String) -> ShortcutCharacters.Press? {
            USKeyPositions.keyCodes.flatMap { code in
                [false, true].map { ShortcutCharacters.Press(keyCode: code, shift: $0, capsLock: false) }
            }.first { USKeyPositions.characters(for: $0) == key }
        }

        /// The text with the selection's ends as `|`, one for a cursor.
        var marked: String {
            let selection: NSRange = textView.selectedRange()
            let text: NSMutableString = NSMutableString(string: textView.string)
            text.insert("|", at: NSMaxRange(selection))
            if selection.length > 0 {
                text.insert("|", at: selection.location)
            }
            return text as String
        }

        /// The mode.
        var mode: VimMode { model.vim.mode }
    }

    /// The windows opened by the test, closed afterwards.
    private var windows: [NSWindow] = []
    /// What VoiceOver was given to say.
    private var said: [String] = []

    /// Record what is said.
    override func setUp() async throws {
        Announcer.post = { [weak self] in self?.said.append($0) }
    }

    /// Close the test's windows.
    override func tearDown() async throws {
        Announcer.post = { _ in }
        windows.forEach { $0.close() }
        windows = []
    }

    /// An editor with the keyboard.
    ///
    /// - Parameters:
    ///   - text: The draft's text with the cursor as `|`.
    ///   - vim: Whether Vim mode is on.
    ///   - keys: Keys to press first.
    ///   - stylesMarkdown: Whether the text is styled.
    /// - Returns: The editor.
    private func editor(
        _ text: String, vim: Bool = true, keys: String = "", stylesMarkdown: Bool = true
    ) throws -> Editor {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addAccount(id: 2, email: "me@example.org")
        let clipboard: NSPasteboard = NSPasteboard.withUniqueName()
        let cursor: Int = (text as NSString).range(of: "|").location
        let model: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: 1, markdown: text.replacingOccurrences(of: "|", with: "")),
            accounts: try service.accounts(), initialFocus: .body, service: service, previewDebounce: .zero,
            autosaveDelay: .seconds(3600))
        model.vim = VimState(register: VimRegister(clipboard: clipboard))
        let settings: KeymapSettings = KeymapSettings(store: MemoryPreferences())
        settings.usesVimMode = vim
        let window: NSWindow = KeyPresses.makeWindow()
        window.setContentSize(NSSize(width: 400, height: 300))
        window.contentView = NSHostingView(rootView: Host(model: model, settings: settings, stylesMarkdown: stylesMarkdown))
        window.layoutIfNeeded()
        windows.append(window)
        Self.spin()
        let textView: MarkdownEditor.MarkdownTextView = try XCTUnwrap(Self.textView(in: window.contentView))
        window.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: cursor, length: 0))
        let editor: Editor = Editor(model: model, settings: settings, window: window, textView: textView, clipboard: clipboard)
        try editor.press(keys)
        return editor
    }

    // MARK: Modes and keys

    /// It opens in Insert; Esc and back, and what is typed reaches the draft.
    func testModes() throws {
        let editor: Editor = try editor("|")
        XCTAssertEqual(editor.mode, .insert)
        try editor.press("hello")
        XCTAssertEqual(editor.model.draft.markdown, "hello")
        try editor.press("␛")
        XCTAssertEqual(editor.mode, .normal)
        XCTAssertEqual(editor.marked, "hell|o")
        try editor.press("jkqz&\t:/ x")
        XCTAssertEqual(editor.model.draft.markdown, "hell", "only x did anything")
        try editor.press("0v")
        XCTAssertEqual(editor.mode, .visual)
        XCTAssertEqual(editor.marked, "|h|ell")
        try editor.press("V")
        XCTAssertEqual(editor.mode, .visualLine)
        XCTAssertEqual(editor.marked, "|hell|")
        try editor.press("␛A!")
        XCTAssertEqual(editor.model.draft.markdown, "hell!")
        XCTAssertEqual(said, ["Normal mode", "Visual mode", "Visual line mode", "Normal mode", "Insert mode"])
    }

    /// The keys typed so far are there for the label.
    func testPendingKeys() throws {
        let editor: Editor = try editor("|one two", keys: "␛2d")
        XCTAssertEqual(editor.model.vim.pendingKeys, "2d")
        try editor.press("␛")
        XCTAssertEqual(editor.model.vim.pendingKeys, "")
        XCTAssertEqual(editor.mode, .normal)
        XCTAssertEqual(editor.textView.string, "one two")
    }

    /// Without Vim mode every key types and Esc is not the text's.
    func testOff() throws {
        let editor: Editor = try editor("|", vim: false)
        try editor.press("jdd")
        XCTAssertEqual(editor.textView.string, "jdd")
        XCTAssertNil(editor.textView.vim)
        XCTAssertFalse(editor.model.vim.hasKeyboard)
        XCTAssertFalse(editor.model.vim.usesEscape)
        XCTAssertEqual(editor.model.handle(.escape), .close)
        XCTAssertTrue(editor.textView.undoManager?.groupsByEvent ?? false)
    }

    /// The switch works at once in an open editor, both ways.
    func testSwitchingWhileOpen() throws {
        let editor: Editor = try editor("|one two", vim: false)
        editor.settings.usesVimMode = true
        Self.spin()
        try editor.press("␛wx")
        XCTAssertEqual(editor.textView.string, "one wo")
        XCTAssertFalse(try XCTUnwrap(editor.textView.vim).cursorView.isHidden)
        editor.settings.usesVimMode = false
        Self.spin()
        XCTAssertNil(editor.textView.vim)
        XCTAssertFalse(editor.textView.subviews.contains { $0 is VimCursorView })
        XCTAssertEqual(editor.textView.insertionPointColor, NSColor(Palette.accent))
        try editor.press("x")
        XCTAssertEqual(editor.textView.string, "one xwo")
        Self.spin()
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.string, "one wo")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.string, "one two")
    }

    /// Esc in the model: the text's own while it has something to end, and in a compose window always.
    func testEscapeInTheModel() throws {
        let editor: Editor = try editor("|one")
        XCTAssertTrue(editor.model.vim.usesEscape)
        XCTAssertEqual(editor.model.handle(.escape), .ignored)
        try editor.press("␛")
        XCTAssertFalse(editor.model.vim.usesEscape)
        XCTAssertEqual(editor.model.handle(.escape), .ignored)
        editor.model.openFromMenu()
        XCTAssertEqual(editor.model.handle(.escape), .handled, "an open menu comes first")
        editor.window.makeFirstResponder(nil)
        XCTAssertEqual(editor.model.handle(.escape), .close, "the address fields and the subject keep their Esc")
    }

    /// Ctrl+[ is Esc, VoiceOver's keys and keys with Command go on, and arrows with Shift select.
    func testModifiers() throws {
        let editor: Editor = try editor("one t|wo")
        try editor.press("[", modifiers: .control)
        XCTAssertEqual(editor.mode, .normal)
        try editor.press("x", modifiers: [.control, .option])
        try editor.press("d", modifiers: .control)
        XCTAssertEqual(editor.textView.string, "one two")
        try editor.press("\u{F703}", keyCode: kVK_RightArrow, modifiers: [.shift, .function, .numericPad])
        XCTAssertEqual(editor.mode, .visual)
        try editor.press("␛0")
        try editor.press("\u{F703}", keyCode: kVK_RightArrow, modifiers: [.function, .numericPad])
        XCTAssertEqual(editor.marked, "o|ne two")
        try editor.press("\u{7F}", keyCode: kVK_Delete, modifiers: [])
        try editor.press("\t", keyCode: kVK_Tab, modifiers: [])
        try editor.press("␍")
        XCTAssertEqual(editor.marked, "o|ne two")
    }

    /// Commands go by the key's position under a layout of another script; `r` types what the key types.
    func testOtherLayout() throws {
        let editor: Editor = try editor("|один два", keys: "␛")
        try editor.press("ц", keyCode: kVK_ANSI_W, modifiers: [])
        XCTAssertEqual(editor.marked, "один |два")
        try editor.press("к", keyCode: kVK_ANSI_R, modifiers: [])
        try editor.press("ц", keyCode: kVK_ANSI_W, modifiers: [])
        XCTAssertEqual(editor.marked, "один |цва")
    }

    // MARK: Undo

    /// One command is one step, one stay in Insert is one, and so is `c` with its typing.
    func testUndoSteps() throws {
        let editor: Editor = try editor("|one two", keys: "ab␍c␛")
        XCTAssertEqual(editor.textView.string, "ab\ncone two")
        try editor.press("wxx")
        XCTAssertEqual(editor.textView.string, "ab\ncone o")
        try editor.press("ciwnew text␛")
        XCTAssertEqual(editor.textView.string, "ab\ncone new text")
        try editor.press("u")
        XCTAssertEqual(editor.marked, "ab\ncone |o")
        try editor.press("u")
        XCTAssertEqual(editor.marked, "ab\ncone |wo")
        try editor.press("2u")
        XCTAssertEqual(editor.marked, "|one two")
        try editor.press("u")
        XCTAssertEqual(editor.marked, "|one two", "nothing is left to undo")
        try editor.press("4␒")
        XCTAssertEqual(editor.textView.string, "ab\ncone new text")
        XCTAssertEqual(editor.model.draft.markdown, "ab\ncone new text")
        XCTAssertEqual(editor.mode, .normal)
    }

    /// ⌘Z does the same, also in the middle of typing, and typing goes on after it.
    func testMenuUndo() throws {
        let editor: Editor = try editor("|", keys: "abc␛xAde")
        let undoManager: UndoManager = try XCTUnwrap(editor.textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        XCTAssertEqual(editor.textView.string, "ab")
        XCTAssertEqual(editor.mode, .insert)
        try editor.press("f␛")
        XCTAssertEqual(editor.textView.string.count, 3)
        undoManager.undo()
        XCTAssertEqual(editor.textView.string, "ab")
        undoManager.undo()
        XCTAssertEqual(editor.textView.string, "abc")
        undoManager.undo()
        XCTAssertEqual(editor.textView.string, "")
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(editor.mode, .normal)
    }

    /// Moving about and going to Insert without typing leave nothing to undo.
    func testNoEmptySteps() throws {
        let editor: Editor = try editor("|one", keys: "␛i␛a␛vly␛")
        XCTAssertFalse(try XCTUnwrap(editor.textView.undoManager).canUndo)
        XCTAssertEqual(editor.textView.undoManager?.groupingLevel, 0)
    }

    /// Undoing the insertion of an image still takes it out of the draft, in any mode.
    func testImageUndo() throws {
        for keys: String in ["", "␛"] {
            let editor: Editor = try editor("a|b", keys: keys)
            editor.model.insertInlineImage(IncomingFile(filename: "Fjord.png", mime: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47])))
            Self.spin()
            XCTAssertEqual(editor.model.draft.attachments.count, 1)
            XCTAssertNotEqual(editor.textView.string, "ab")
            editor.textView.undoManager?.undo()
            XCTAssertEqual(editor.textView.string, "ab")
            XCTAssertEqual(editor.model.draft.attachments.count, 0)
            editor.textView.undoManager?.redo()
            XCTAssertEqual(editor.model.draft.attachments.count, 1)
        }
    }

    /// An image copied with `y` is put in with its file: into its own draft
    /// after the insertion was undone, and into another one. Undo takes both
    /// out again, Redo puts both back.
    func testAnImageIsPutInWithItsFile() throws {
        let png: Data = try InlineImageSizeTests.png(width: 40)
        for isOther in [false, true] {
            let source: Editor = try editor("|")
            source.model.insertInlineImage(IncomingFile(filename: "Fjord.png", mime: "image/png", data: png))
            Self.spin()
            let text: String = source.textView.string
            try source.press("␛0vyu")
            XCTAssertEqual(source.model.draft.attachments, [])
            let target: Editor = isOther ? try editor("|", keys: "␛") : source
            target.model.vim.register.keep(
                try XCTUnwrap(source.model.vim.register.content), images: source.model.vim.register.images, copies: false)
            for step in ["p", "u", "␒"] {
                try target.press(step)
                let name: String = "\(step), other draft: \(isOther)"
                let isThere: Bool = step != "u"
                XCTAssertEqual(target.textView.string, isThere ? text : "", name)
                XCTAssertEqual(target.model.draft.markdown, isThere ? text : "", name)
                XCTAssertEqual(target.model.draft.attachments.map(\.data), isThere ? [png] : [], name)
                XCTAssertEqual(target.textView.imageTokenReferences().count, isThere ? 1 : 0, name)
            }
            try target.press("p")
            XCTAssertEqual(target.model.draft.attachments.count, 1, "shown twice, sent once")
            XCTAssertEqual(target.textView.imageTokenReferences().count, 2)
        }
    }

    /// The same with ⌘C and ⌘V, or a drag, with and without Vim mode; `y` and ⌘V too.
    func testAPastedImageComesWithItsFile() throws {
        let png: Data = try InlineImageSizeTests.png(width: 40)
        for (usesVim, yanks) in [(false, false), (true, false), (true, true)] {
            let source: Editor = try editor("|", vim: usesVim)
            source.model.insertInlineImage(IncomingFile(filename: "Fjord.png", mime: "image/png", data: png))
            Self.spin()
            let text: String = source.textView.string
            if yanks {
                try source.press("␛0vy")
            } else {
                source.textView.selectAll(nil)
                XCTAssertTrue(source.textView.writeSelection(to: source.clipboard, types: source.textView.writablePasteboardTypes))
            }
            let target: Editor = try editor("one |two", vim: usesVim)
            let undoManager: UndoManager = try XCTUnwrap(target.textView.undoManager)
            XCTAssertTrue(target.textView.readSelection(from: source.clipboard, type: .string))
            for step in ["paste", "undo", "redo"] {
                switch step {
                case "undo": undoManager.undo()
                case "redo": undoManager.redo()
                // Deliberate fallback: the paste is done.
                default: break
                }
                Self.spin()
                let name: String = "\(step), Vim mode: \(usesVim), y: \(yanks)"
                let isThere: Bool = step != "undo"
                XCTAssertEqual(target.textView.string, isThere ? "one \(text)two" : "one two", name)
                XCTAssertEqual(target.model.draft.markdown, target.textView.string, name)
                XCTAssertEqual(target.model.draft.attachments.map(\.data), isThere ? [png] : [], name)
                XCTAssertEqual(target.textView.imageTokenReferences().count, isThere ? 1 : 0, name)
            }
            XCTAssertTrue(target.textView.readSelection(from: source.clipboard, type: .string))
            XCTAssertEqual(target.model.draft.attachments.count, 1, "shown twice, sent once")
            XCTAssertEqual(source.model.draft.attachments.count, 1)
        }
    }

    /// What is dragged, or copied elsewhere, leaves the images of the clipboard as they are.
    func testEachPasteboardHasItsOwnImages() throws {
        let sources: [(editor: Editor, png: Data)] = try [40, 50].map { width in
            let png: Data = try InlineImageSizeTests.png(width: width)
            let source: Editor = try editor("|", vim: false)
            source.model.insertInlineImage(IncomingFile(filename: "Fjord.png", mime: "image/png", data: png))
            Self.spin()
            source.textView.selectAll(nil)
            XCTAssertTrue(source.textView.writeSelection(to: source.clipboard, types: source.textView.writablePasteboardTypes))
            return (source, png)
        }
        for (source, png) in sources {
            let target: Editor = try editor("|", vim: false)
            XCTAssertTrue(target.textView.readSelection(from: source.clipboard, type: .string))
            XCTAssertEqual(target.model.draft.attachments.map(\.data), [png])
        }
    }

    /// A pasted image too large for the draft is refused with the notice, with its text.
    func testAPastedImageThatIsTooLargeIsNotPutIn() throws {
        let editor: Editor = try editor("one|", vim: false)
        let image: ComposeAttachment = ComposeAttachment(
            filename: "Fjord.png", mime: "image/png", data: Data(count: ComposeModel.maxBytes + 1), inlineCid: "large@example.com")
        CopiedImages.shared.keep([image], of: editor.clipboard)
        editor.clipboard.clearContents()
        editor.clipboard.setString("![Fjord](cid:large@example.com)", forType: .string)
        XCTAssertFalse(editor.textView.readSelection(from: editor.clipboard, type: .string))
        XCTAssertEqual(editor.marked, "one|")
        XCTAssertEqual(editor.model.draft.attachments, [])
        XCTAssertNotNil(editor.model.attachmentNotice)
    }

    /// An image too large for the draft is refused with the notice, and its text is not put in.
    func testAnImageThatIsTooLargeIsNotPutIn() throws {
        let editor: Editor = try editor("|one", keys: "␛")
        let image: ComposeAttachment = ComposeAttachment(
            filename: "Fjord.png", mime: "image/png", data: Data(count: ComposeModel.maxBytes + 1), inlineCid: "fjord@example.com")
        editor.model.vim.register.keep(
            VimRegisterContent(text: "![Fjord](cid:fjord@example.com)", isLinewise: false), images: [image], copies: false)
        try editor.press("p")
        XCTAssertEqual(editor.marked, "|one")
        XCTAssertEqual(editor.model.draft.attachments, [])
        XCTAssertNotNil(editor.model.attachmentNotice)
    }

    /// Nothing between two quotes or brackets is selected as nothing, so what follows leaves the pair whole.
    func testAnEmptyPairStaysWhole() throws {
        for (pair, object) in [("\"\"", "\""), ("()", "(")] {
            let start: String = "say \(pair.prefix(1))|\(pair.suffix(1)) x"
            let register: VimRegisterContent = VimRegisterContent(text: "kept", isLinewise: false)
            for (keys, result) in [("d", pair), ("y", pair), ("cab␛", "\(pair.prefix(1))ab\(pair.suffix(1))"), ("p", "\(pair.prefix(1))kept\(pair.suffix(1))")] {
                let editor: Editor = try editor(start, keys: "␛vi\(object)")
                editor.model.vim.register.keep(register, copies: false)
                XCTAssertEqual(editor.mode, .visual)
                XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 5, length: 0))
                try editor.press(keys)
                XCTAssertEqual(editor.textView.string, "say \(result) x", keys)
                XCTAssertEqual(editor.mode, .normal, keys)
                XCTAssertEqual(editor.model.vim.register.content, register, keys)
            }
            // A motion goes on from there as an ordinary selection.
            let editor: Editor = try editor(start, keys: "␛vi\(object)l")
            XCTAssertEqual(editor.textView.selectedRange().length, 2)
        }
    }

    /// `.` repeats what was really typed, corrections included.
    func testRepeatOfTyping() throws {
        let editor: Editor = try editor("|\n", keys: "␛ihelo")
        try editor.press("\u{7F}", keyCode: kVK_Delete, modifiers: [])
        try editor.press("lo␛j.")
        XCTAssertEqual(editor.textView.string, "hello\nhello")
        try editor.press("3iab␛")
        XCTAssertEqual(editor.textView.string, "hello\nhellabababo")
    }

    /// What the text view does from the menus or a service is a step of its own in any mode, never an exception.
    func testStepsOfTheTextView() throws {
        let board: NSPasteboard = NSPasteboard.withUniqueName()
        for keys: String in ["", "␛"] {
            let editor: Editor = try editor("one |two", keys: keys)
            let textView: MarkdownEditor.MarkdownTextView = editor.textView
            let edits: [(name: String, edit: () -> Void)] = [
                ("delete", { textView.delete(nil) }), ("deleteWordForward", { textView.deleteWordForward(nil) }),
                ("transpose", { textView.transpose(nil) }), ("uppercaseWord", { textView.uppercaseWord(nil) }),
                ("yank", { textView.yank(nil) }), ("insertNewline", { textView.insertNewline(nil) }),
                ("readSelection", { board.clearContents(); board.setString("new", forType: .string); _ = textView.readSelection(from: board) }),
                ("bold", { textView.applyFormat(.bold) }), ("insertMarkdown", { textView.insertMarkdown("md") }),
                ("spelling", { textView.replaceCharactersByUser(in: NSRange(location: 0, length: 3), with: "two") }),
            ]
            for (name, edit) in edits {
                textView.setSelectedRange(NSRange(location: 4, length: name == "delete" ? 2 : 0))
                let before: String = textView.string
                edit()
                try editor.press("␛")
                XCTAssertEqual(textView.undoManager?.groupingLevel, 0, name)
                guard textView.string != before else {
                    continue
                }
                textView.undoManager?.undo()
                XCTAssertEqual(textView.string, before, name)
                if keys.isEmpty {
                    try editor.press("i")
                }
            }
        }
    }

    // MARK: Copying

    /// `y` goes to the clipboard and `d` does not; `p` takes what either took.
    func testClipboard() throws {
        let editor: Editor = try editor("|one two", keys: "␛yw")
        XCTAssertEqual(editor.clipboard.string(forType: .string), "one ")
        try editor.press("wdiw")
        XCTAssertEqual(editor.clipboard.string(forType: .string), "one ")
        try editor.press("0P")
        XCTAssertEqual(editor.textView.string, "twoone ")
    }

    /// What one editor copied another pastes.
    func testSharedRegister() throws {
        let register: VimRegister = VimRegister(clipboard: NSPasteboard.withUniqueName())
        XCTAssertTrue(VimState().register === VimState().register)
        XCTAssertFalse(VimState().register === VimState(register: register).register)
    }

    // MARK: Text that is not typed

    /// While an input method composes, keys are its own; the text is one step and `.` repeats it.
    func testInputMethod() throws {
        let editor: Editor = try editor("|")
        editor.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(try XCTUnwrap(editor.textView.vim).handle(try Self.event("\u{1B}", keyCode: kVK_Escape)), .native)
        editor.textView.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        try editor.press("␛.")
        XCTAssertEqual(editor.textView.string, "日日本本")
        try editor.press("uu")
        XCTAssertEqual(editor.textView.string, "")
    }

    /// Dictated text and the like go in in any mode, as a step of its own.
    func testInsertedText() throws {
        let editor: Editor = try editor("o|ne", keys: "␛l")
        editor.textView.insertText("new", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.textView.string, "onewne")
        XCTAssertEqual(editor.mode, .normal)
        try editor.press("u")
        XCTAssertEqual(editor.textView.string, "one")
    }

    /// A draft that takes no edit keeps its text, and the editor its keys.
    func testRefusedEdits() throws {
        let editor: Editor = try editor("|one two", keys: "x␛")
        editor.model.phase = .sent(outboxID: 1)
        try editor.press("dwuxp")
        XCTAssertEqual(editor.textView.string, "xone two")
        XCTAssertEqual(editor.mode, .normal)
        try editor.press("w")
        XCTAssertEqual(editor.marked, "xone |two")
        XCTAssertEqual(editor.textView.undoManager?.groupingLevel, 0)
        try editor.press("vd")
        XCTAssertEqual(editor.mode, .visual)
        try editor.press("␛")
        editor.model.phase = .editing
        try editor.press("x")
        XCTAssertEqual(editor.textView.string, "xone wo")
    }

    /// Text replaced from outside keeps the mode and a cursor inside it.
    func testReplacedText() throws {
        let editor: Editor = try editor("one two thre|e", keys: "␛2d")
        editor.model.setMarkdown("one")
        Self.spin()
        XCTAssertEqual(editor.mode, .normal)
        XCTAssertEqual(editor.marked, "on|e")
        XCTAssertEqual(editor.model.vim.pendingKeys, "")
        try editor.press("x")
        XCTAssertEqual(editor.textView.string, "on")
        try editor.press("uu")
        XCTAssertEqual(editor.textView.string, "one", "the steps before it are forgotten")
    }

    /// A selection made by the text view is a visual one, a click keeps the mode, and formatting works on it.
    func testSelectionByTheView() throws {
        let editor: Editor = try editor("|one two", keys: "␛")
        editor.textView.setSelectedRange(NSRange(location: 4, length: 3))
        XCTAssertEqual(editor.mode, .visual)
        editor.textView.applyFormat(.bold)
        XCTAssertEqual(editor.textView.string, "one **two**")
        try editor.press("␛u")
        XCTAssertEqual(editor.textView.string, "one two")
        editor.textView.setSelectedRange(NSRange(location: 7, length: 0))
        XCTAssertEqual(editor.mode, .normal)
        XCTAssertEqual(editor.marked, "one tw|o")
        try editor.press("i")
        editor.textView.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertEqual(editor.mode, .insert)
    }

    /// Dropped text and images go in where they are dropped, also at the end of a line, as one step.
    func testDrops() throws {
        let editor: Editor = try editor("|one\nx", keys: "␛")
        let vim: VimController = try XCTUnwrap(editor.textView.vim)
        vim.beginDrop()
        editor.textView.setSelectedRange(NSRange(location: 3, length: 0))
        editor.textView.insertText(" two", replacementRange: editor.textView.selectedRange())
        editor.textView.insertText("", replacementRange: NSRange(location: 0, length: 1))
        vim.endDrop()
        XCTAssertEqual(editor.textView.string, "ne two\nx")
        try editor.press("u")
        XCTAssertEqual(editor.textView.string, "one\nx", "text moved within the message is one step")

        // An image comes later, once its file was read.
        vim.beginDrop()
        editor.textView.setSelectedRange(NSRange(location: 3, length: 0))
        vim.endDrop()
        Self.spin()
        XCTAssertEqual(editor.mode, .normal)
        editor.textView.insertMarkdown("![a](cid:1)")
        XCTAssertEqual(editor.textView.string, "one![a](cid:1)\nx")
    }

    /// Shift with an arrow moves the end of the selection that it moved before, and so do the keys after it.
    func testSelectionToTheLeft() throws {
        let editor: Editor = try editor("abcde|fgh", keys: "␛l")
        let arrow: NSEvent.ModifierFlags = [.shift, .function, .numericPad]
        for _ in 0..<3 {
            try editor.press("\u{F702}", keyCode: kVK_LeftArrow, modifiers: arrow)
        }
        try editor.press("\u{F703}", keyCode: kVK_RightArrow, modifiers: arrow)
        XCTAssertEqual(editor.marked, "abc|de|fgh")
        try editor.press("h")
        XCTAssertEqual(editor.marked, "ab|cde|fgh")
    }

    /// Keys of VoiceOver never change the text.
    func testVoiceOverKeysDoNotDelete() throws {
        let editor: Editor = try editor("one two| three", keys: "␛")
        for (key, code): (String, Int) in [("\u{7F}", kVK_Delete), ("\u{F728}", kVK_ForwardDelete), ("\r", kVK_Return)] {
            try editor.press(key, keyCode: code, modifiers: [.control, .option])
        }
        XCTAssertEqual(editor.textView.string, "one two three")
    }

    /// A composition that is given up changes nothing. The text view records it, so it is a step of its own.
    func testCancelledComposition() throws {
        let editor: Editor = try editor("|", keys: "abc␛a")
        let nowhere: NSRange = NSRange(location: NSNotFound, length: 0)
        editor.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
        editor.textView.setMarkedText("", selectedRange: NSRange(), replacementRange: nowhere)
        try editor.press("␛")
        XCTAssertEqual(editor.textView.string, "abc")
        try editor.press("uu")
        XCTAssertEqual(editor.textView.string, "")
    }

    // MARK: On screen

    /// `j` and `k` go by the lines on screen and keep the column; `dd` takes the whole paragraph.
    func testWrappedLines() throws {
        let long: String = String(repeating: "word ", count: 40)
        let editor: Editor = try editor("|" + long + "\nend", keys: "␛6lj")
        let first: Int = editor.textView.selectedRange().location
        XCTAssertGreaterThan(first, 20)
        XCTAssertLessThan(first, long.count)
        try editor.press("k")
        XCTAssertEqual(editor.textView.selectedRange().location, 6)
        try editor.press("99j")
        XCTAssertGreaterThan(editor.textView.selectedRange().location, long.count)
        try editor.press("ggdd")
        XCTAssertEqual(editor.textView.string, "end")
    }

    /// The block is as wide as its character, 18 high and in the line; an empty line has a space's.
    func testBlockCursor() throws {
        let editor: Editor = try editor("|Wi\n\n", keys: "␛")
        let cursor: VimCursorView = try XCTUnwrap(editor.textView.vim).cursorView
        XCTAssertFalse(cursor.isHidden)
        let wide: NSRect = cursor.frame
        XCTAssertEqual(wide.height, Metrics.scaled(18))
        let font: NSFont = Typography.messageEditorFont()
        XCTAssertEqual(
            wide.midY, try XCTUnwrap(cursor.place).baseline - (font.ascender + font.descender) / 2, accuracy: 0.6,
            "it covers the letters evenly")
        XCTAssertEqual(cursor.place?.character?.string, "W")
        try editor.press("l")
        XCTAssertLessThan(cursor.frame.width, wide.width / 2)
        XCTAssertEqual(cursor.frame.minX, wide.maxX, accuracy: 0.6)
        try editor.press("j")
        XCTAssertEqual(cursor.frame.minX, 0)
        XCTAssertGreaterThan(cursor.frame.width, 2)
        XCTAssertEqual(cursor.frame.midY, wide.midY + Typography.messageEditorLineHeight, accuracy: 0.6)
        try editor.press("j")
        XCTAssertEqual(cursor.frame.midY, wide.midY + 2 * Typography.messageEditorLineHeight, accuracy: 0.6, "the empty last line")
        XCTAssertEqual(editor.textView.insertionPointColor, .clear)
        try editor.press("i")
        XCTAssertTrue(cursor.isHidden)
        XCTAssertEqual(editor.textView.insertionPointColor, NSColor(Palette.accent))
    }

    /// Text put into an empty quick reply has the editor's font.
    func testFontOfPastedText() throws {
        let editor: Editor = try editor("|a", keys: "␛yyddP", stylesMarkdown: false)
        XCTAssertEqual(editor.textView.string, "a\n")
        XCTAssertEqual(editor.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, Typography.messageEditorFont())
    }

    // MARK: Helpers

    /// A key press.
    ///
    /// - Parameters:
    ///   - characters: What it types.
    ///   - keyCode: Its key code.
    ///   - modifiers: The modifiers.
    ///   - window: The window it is for.
    /// - Returns: The event.
    private static func event(
        _ characters: String, keyCode: Int, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)))
    }

    /// Let queued main-thread work and SwiftUI updates run.
    private static func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    /// The editor's text view, depth first.
    ///
    /// - Parameter view: The root.
    /// - Returns: The view, or `nil`.
    private static func textView(in view: NSView?) -> MarkdownEditor.MarkdownTextView? {
        guard let view else {
            return nil
        }
        return view as? MarkdownEditor.MarkdownTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }
}

extension NSTextView {
    /// Replace a part of the text the way the spelling menu does.
    ///
    /// - Parameters:
    ///   - range: The part.
    ///   - text: The new text.
    fileprivate func replaceCharactersByUser(in range: NSRange, with text: String) {
        guard shouldChangeText(in: range, replacementString: text) else {
            return
        }
        replaceCharacters(in: range, with: text)
        didChangeText()
        undoManager?.setActionName("Spelling")
    }
}
