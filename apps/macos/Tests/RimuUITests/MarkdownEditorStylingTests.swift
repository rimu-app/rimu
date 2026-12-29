import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// The compose editor draws Markdown formatted while it is written and
/// applies the formatting actions, and the stored text stays plain Markdown.
@MainActor
final class MarkdownEditorStylingTests: XCTestCase {
    /// What the hosted editor reads and reports.
    @Observable
    final class Draft {
        /// The text given to the editor.
        var text: String
        /// The formatting request given to the editor.
        var request: MarkdownFormatRequest?
        /// Every text the editor reported.
        var reported: [String] = []

        /// Create a draft.
        ///
        /// - Parameter text: The starting text.
        init(text: String) {
            self.text = text
        }
    }

    /// A text field above the editor (somewhere else for the keyboard to be).
    struct Host: View {
        /// The draft.
        let draft: Draft
        /// Whether the editor styles Markdown.
        var styles: Bool = true
        /// The field's text.
        @State private var address: String = ""

        /// The field and the editor.
        var body: some View {
            VStack {
                TextField("", text: $address)
                MarkdownEditor(
                    text: draft.text, focusAtStart: false, stylesMarkdown: styles, formatRequest: draft.request,
                    onChange: { text in
                        draft.text = text
                        draft.reported.append(text)
                    })
            }
            .frame(width: 400, height: 300)
        }
    }

    /// The windows opened by the test, closed afterwards.
    private var windows: [NSWindow] = []

    /// Close the test's windows.
    override func tearDown() async throws {
        for window in windows {
            window.close()
        }
        windows = []
    }

    /// Host an editor in a window.
    ///
    /// - Parameters:
    ///   - draft: The draft.
    ///   - styles: Whether the editor styles Markdown.
    /// - Returns: The editor's text view.
    private func editor(_ draft: Draft, styles: Bool = true) throws -> MarkdownEditor.MarkdownTextView {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(draft: draft, styles: styles))
        window.layoutIfNeeded()
        windows.append(window)
        Self.spin()
        return try XCTUnwrap(Self.first(MarkdownEditor.MarkdownTextView.self, in: window.contentView))
    }

    /// The font at a character of the editor's text.
    ///
    /// - Parameters:
    ///   - needle: Text whose first character is looked at.
    ///   - textView: The editor.
    /// - Returns: The font there.
    private func font(at needle: String, in textView: NSTextView) throws -> NSFont {
        let location: Int = (textView.string as NSString).range(of: needle).location
        XCTAssertNotEqual(location, NSNotFound, needle)
        return try XCTUnwrap(textView.textStorage?.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
    }

    /// Whether a font is semibold or heavier.
    ///
    /// - Parameter font: The font.
    /// - Returns: True for a bold-trait font.
    private func isSemibold(_ font: NSFont) -> Bool {
        font.fontDescriptor.symbolicTraits.contains(.bold)
    }

    /// The sample draws each style with its font and leaves the string alone.
    func testFontsFollowTheMarkdown() throws {
        let text: String =
            "Plain **bold** *slanted* `code` ~~gone~~\n## Hours\n| Week | Hours |\n| ---- | ----- |\n```\nfenced\n```\nafter"
        let draft: Draft = Draft(text: text)
        let textView: MarkdownEditor.MarkdownTextView = try editor(draft)
        let body: NSFont = Typography.messageEditorFont()

        XCTAssertEqual(try font(at: "Plain", in: textView), body)
        XCTAssertEqual(try font(at: "**bold", in: textView), body, "markers keep the body font")
        let bold: NSFont = try font(at: "bold", in: textView)
        XCTAssertTrue(isSemibold(bold))
        XCTAssertEqual(bold.pointSize, 14)
        let italic: NSFont = try font(at: "slanted", in: textView)
        XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertFalse(isSemibold(italic))
        for needle in ["code", "| Week", "| ----", "fenced", "```"] {
            let mono: NSFont = try font(at: needle, in: textView)
            XCTAssertEqual(mono.pointSize, 13, needle)
            XCTAssertTrue(mono.isFixedPitch || mono.fontName.contains("Mono"), needle)
        }
        let heading: NSFont = try font(at: "## Hours", in: textView)
        XCTAssertTrue(isSemibold(heading))
        XCTAssertEqual(heading.pointSize, 17)
        XCTAssertEqual(try font(at: "after", in: textView), body)

        let struck: Int = (text as NSString).range(of: "gone").location
        XCTAssertEqual(
            textView.textStorage?.attribute(.strikethroughStyle, at: struck, effectiveRange: nil) as? Int,
            NSUnderlineStyle.single.rawValue)
        XCTAssertNil(textView.textStorage?.attribute(.strikethroughStyle, at: 0, effectiveRange: nil))

        XCTAssertEqual(textView.string, text, "the stored text is the plain Markdown")
        XCTAssertFalse(textView.isRichText)
        XCTAssertEqual(draft.reported, [], "styling is not an edit")
    }

    /// The line height stays fixed on every line, the heading included.
    func testLineHeightStaysFixed() throws {
        let textView: MarkdownEditor.MarkdownTextView = try editor(Draft(text: "a\n## Heading\n`code`\n| t |"))
        let storage: NSTextStorage = try XCTUnwrap(textView.textStorage)
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            let paragraph: NSParagraphStyle? = value as? NSParagraphStyle
            XCTAssertEqual(paragraph?.minimumLineHeight, Typography.messageEditorLineHeight)
            XCTAssertEqual(paragraph?.maximumLineHeight, Typography.messageEditorLineHeight)
        }
    }

    /// Text that something else puts in with its own look, as Writing Tools
    /// do with a rewritten list, takes the body's line height and colour,
    /// so that typing before it moves no lines.
    func testTextPutInTakesTheLookOfTheBody() throws {
        for styles in [true, false] {
            let draft: Draft = Draft(text: "Hello\n@\nSam")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            let storage: NSTextStorage = try XCTUnwrap(textView.textStorage)
            let range: NSRange = (textView.string as NSString).range(of: "@")
            let lines: String = "Is the pond open?\nCan we go by bus?"
            XCTAssertTrue(textView.shouldChangeText(in: range, replacementString: lines))
            storage.replaceCharacters(
                in: range,
                with: NSAttributedString(
                    string: lines, attributes: [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: NSParagraphStyle.default]))
            textView.didChangeText()

            XCTAssertEqual(draft.text, "Hello\n\(lines)\nSam")
            let layout: NSLayoutManager = try XCTUnwrap(textView.layoutManager)
            var heights: [CGFloat] = []
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { frame, _, _, _, _ in
                heights.append(frame.height)
            }
            XCTAssertEqual(heights, Array(repeating: Typography.messageEditorLineHeight, count: 4), "styles: \(styles)")
            XCTAssertEqual(try font(at: "Can we", in: textView), Typography.messageEditorFont())
            XCTAssertNotNil(storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil))
        }
    }

    /// Writing Tools fill the space behind the text with the text view's
    /// background colour, also when it draws none: it is clear.
    func testWritingToolsLeaveTheBackgroundAsItIs() throws {
        let textView: MarkdownEditor.MarkdownTextView = try editor(Draft(text: "Hello"))
        XCTAssertFalse(textView.drawsBackground)
        XCTAssertEqual(textView.backgroundColor.alphaComponent, 0)
    }

    /// Put a rich text list in place of a sign, as Writing Tools do.
    ///
    /// - Parameters:
    ///   - textView: The editor.
    ///   - list: The list's lines with their tabs.
    ///   - formats: The lists the lines are in, the outermost first.
    ///   - sign: What the list replaces.
    private func putInList(
        _ textView: NSTextView, _ list: String = list, formats: [NSTextList.MarkerFormat] = [.decimal], at sign: String = "@"
    ) throws {
        let paragraph: NSMutableParagraphStyle = NSMutableParagraphStyle()
        paragraph.textLists = formats.map { NSTextList(markerFormat: $0, options: 0) }
        let range: NSRange = (textView.string as NSString).range(of: sign)
        XCTAssertTrue(textView.shouldChangeText(in: range, replacementString: list))
        try XCTUnwrap(textView.textStorage).replaceCharacters(
            in: range, with: NSAttributedString(string: list, attributes: [.paragraphStyle: paragraph]))
        textView.didChangeText()
        Self.spin()
    }

    /// A list with tabs around its numbers.
    private static let list: String = "\t1.\tIs the pond open?\n\t2.\tCan we go by bus?"

    /// A list of Writing Tools is Markdown in the draft at once and in the
    /// editor when they are done, and Undo brings no tabs to the draft.
    func testListsOfWritingToolsBecomeMarkdown() throws {
        let markdown: String = "Hello\n\n1. Is the pond open?\n2. Can we go by bus?\n\nSam"
        for styles in [true, false] {
            let draft: Draft = Draft(text: "Hello\n\n@\n\nSam")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            try putInList(textView)
            XCTAssertEqual(draft.text, markdown)
            XCTAssertEqual(textView.string, "Hello\n\n\(Self.list)\n\nSam", "theirs until they are done")

            if #available(macOS 15.0, *) {
                try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator).textViewWritingToolsDidEnd(textView)
                Self.spin()
                XCTAssertEqual(textView.string, markdown)
                XCTAssertEqual(draft.text, markdown)
                textView.undoManager?.undo()
                XCTAssertEqual(textView.string, "Hello\n\n\(Self.list)\n\nSam")
                XCTAssertEqual(draft.text, markdown, "the draft never has the tabs")
            }
        }
    }

    /// A list right between two lines gets blank lines around it, so neither
    /// is taken into it and its first number counts. One beside items gets none.
    func testListsAreSetApartFromTheTextAround() throws {
        let cases: [(before: String, after: String)] = [
            ("@\nThanks, Sam", "1. Is the pond open?\n2. Can we go by bus?\n\nThanks, Sam"),
            ("Two questions\n@", "Two questions\n\n1. Is the pond open?\n2. Can we go by bus?"),
            ("Two\n@\nThanks", "Two\n\n1. Is the pond open?\n2. Can we go by bus?\n\nThanks"),
            ("@\n\tThanks\tSam", "1. Is the pond open?\n2. Can we go by bus?\n\n\tThanks\tSam"),
            ("Version\n10.\n@", "Version\n10.\n\n1. Is the pond open?\n2. Can we go by bus?"),
            ("@\n   10. Bye", "1. Is the pond open?\n2. Can we go by bus?\n\n   10. Bye"),
            ("1. Hello\n@\n3. Bye", "1. Hello\n1. Is the pond open?\n2. Can we go by bus?\n3. Bye"),
        ]
        for styles in [true, false] {
            for (before, after) in cases {
                let draft: Draft = Draft(text: before)
                let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
                try putInList(textView)
                let rich: String = textView.string
                XCTAssertEqual(draft.text, after)

                try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator).writeListStarts(in: textView)
                Self.spin()
                XCTAssertEqual(textView.string, after)
                XCTAssertEqual(draft.text, after)
                textView.undoManager?.undo()
                XCTAssertEqual(textView.string, rich)
                XCTAssertEqual(draft.text, after)
            }
        }
    }

    /// An inner line that arrives after the line it belongs to is indented
    /// to that line's text, also when that is Markdown already.
    func testAnInnerListArrivesAfterItsOuterLine() throws {
        for (styles, isWritten) in [(true, false), (true, true), (false, false), (false, true)] {
            let draft: Draft = Draft(text: "@\n#")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            let coordinator: MarkdownEditor.Coordinator = try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator)
            try putInList(textView, "\t10.\tOuter")
            if isWritten {
                coordinator.writeListStarts(in: textView)
                Self.spin()
            }
            try putInList(textView, "\t◦\tInner", formats: [.decimal, .circle], at: "#")
            let markdown: String = isWritten ? "10. Outer\n\n    - Inner" : "10. Outer\n    - Inner"
            XCTAssertEqual(draft.text, markdown)
            coordinator.writeListStarts(in: textView)
            Self.spin()
            XCTAssertEqual(textView.string, markdown)
            XCTAssertEqual(draft.text, markdown)
        }
    }

    /// An inner line belongs to the item before it also when that one has
    /// more lines of its own.
    func testAnInnerListArrivesAfterMoreLinesOfItsItem() throws {
        for styles in [true, false] {
            let draft: Draft = Draft(text: "@\n    Additional detail\n#")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            try putInList(textView, "\t10.\tOuter")
            try putInList(textView, "\t◦\tInner", formats: [.decimal, .circle], at: "#")
            XCTAssertEqual(draft.text, "10. Outer\n\n    Additional detail\n\n    - Inner")
        }
    }

    /// An inner list that was written before its outer line arrives is
    /// indented to that line's text then, in one edit with it.
    func testAnInnerListArrivesBeforeItsOuterLine() throws {
        for styles in [true, false] {
            let draft: Draft = Draft(text: "@\n#\nBye")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            let coordinator: MarkdownEditor.Coordinator = try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator)
            try putInList(textView, "\t◦\tInner\n\t◦\tSecond", formats: [.decimal, .circle], at: "#")
            coordinator.writeListStarts(in: textView)
            Self.spin()
            XCTAssertEqual(textView.string, "@\n\n   - Inner\n   - Second\n\nBye")
            textView.insertText("s", replacementRange: NSRange(location: (textView.string as NSString).range(of: "\n\nBye").location, length: 0))
            XCTAssertEqual(draft.text, textView.string, "written lines are left alone")

            try putInList(textView, "\t10.\tOuter")
            let markdown: String = "10. Outer\n\n    - Inner\n    - Seconds\n\nBye"
            XCTAssertEqual(draft.text, markdown)
            coordinator.writeListStarts(in: textView)
            Self.spin()
            XCTAssertEqual(textView.string, markdown)
            textView.undoManager?.undo()
            XCTAssertEqual(draft.text, markdown)
            textView.undoManager?.redo()
            XCTAssertEqual(textView.string, markdown)
            XCTAssertEqual(draft.text, markdown)
        }
    }

    /// An inner line written under one item is indented to another one that
    /// arrives between them.
    func testAnItemArrivesAboveAnInnerList() throws {
        for styles in [true, false] {
            let draft: Draft = Draft(text: "9. Previous\n@\n#")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            let coordinator: MarkdownEditor.Coordinator = try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator)
            try putInList(textView, "\t◦\tInner", formats: [.decimal, .circle], at: "#")
            coordinator.writeListStarts(in: textView)
            Self.spin()
            XCTAssertEqual(textView.string, "9. Previous\n@\n\n   - Inner")
            try putInList(textView, "\t10.\tOuter")
            coordinator.writeListStarts(in: textView)
            Self.spin()
            XCTAssertEqual(textView.string, "9. Previous\n10. Outer\n\n    - Inner")
            XCTAssertEqual(draft.text, textView.string)
        }
    }

    /// A list put in leaves the lists before it, and the ones after other text, as they are.
    func testAnotherListIsLeftAlone() throws {
        for styles in [true, false] {
            let draft: Draft = Draft(text: "%\nStart\n\n@\n#\nEnd\n\n%")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            let coordinator: MarkdownEditor.Coordinator = try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator)
            try putInList(textView, "\t◦\tInner", formats: [.decimal, .circle], at: "#")
            coordinator.writeListStarts(in: textView)
            Self.spin()
            textView.insertText("10. Outer", replacementRange: (textView.string as NSString).range(of: "@"))
            Self.spin()
            for _ in 0..<2 {
                try putInList(textView, "\t•\tOther", formats: [.disc], at: "%")
                coordinator.writeListStarts(in: textView)
                Self.spin()
            }
            XCTAssertEqual(
                textView.string, "- Other\n\nStart\n\n10. Outer\n\n   - Inner\n\nEnd\n\n- Other")
            XCTAssertEqual(draft.text, textView.string)
        }
    }

    /// An inner line after an item with a tab around its marker or without
    /// text, and one after a heading without text, which belongs to no item before it.
    func testInnerListsFollowTheMarkdownBeforeThem() throws {
        for styles in [true, false] {
            for (before, formats, after) in [
                ("10.\tOuter\n%", [NSTextList.MarkerFormat.decimal, .circle], "10.\tOuter\n    - Inner"),
                ("10. \n%", [.decimal, .circle], "10. \n    - Inner"), ("10.\n%", [.decimal, .circle], "10.\n    - Inner"),
                ("- Outer\n\t- Middle\n%", [.disc, .circle, .circle], "- Outer\n\t- Middle\n      - Inner"),
            ] {
                let draft: Draft = Draft(text: before)
                try putInList(try editor(draft, styles: styles), "\t◦\tInner", formats: formats, at: "%")
                XCTAssertEqual(draft.text, after)
            }

            let draft: Draft = Draft(text: "9. Previous\n@\n    - Existing\n#\n%")
            let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
            let coordinator: MarkdownEditor.Coordinator = try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator)
            for (list, formats, sign) in [
                ("\t◦\tInner", [NSTextList.MarkerFormat.decimal, .circle], "%"), ("\t10.\tOuter", [.decimal], "@"),
            ] {
                try putInList(textView, list, formats: formats, at: sign)
                coordinator.writeListStarts(in: textView)
                Self.spin()
            }
            XCTAssertEqual(textView.string, "9. Previous\n10. Outer\n    - Existing\n#\n\n   - Inner")
            XCTAssertEqual(draft.text, textView.string)
        }
    }

    /// After Undo, two items are joined into one line: the start inside the
    /// line is text, and the draft goes on following the editor.
    func testItemsAreJoinedAfterUndo() throws {
        let lists: [(list: String, format: NSTextList.MarkerFormat, joined: String)] = [
            ("\t1.\tOne\n\t2.\tTwo", .decimal, "1. One\t2.\tTwo"), ("\t•\t\n\t•\t", .disc, "- \t•\t"),
        ]
        for styles in [true, false] {
            for (list, format, joined) in lists {
                let draft: Draft = Draft(text: "@")
                let textView: MarkdownEditor.MarkdownTextView = try editor(draft, styles: styles)
                let coordinator: MarkdownEditor.Coordinator = try XCTUnwrap(textView.delegate as? MarkdownEditor.Coordinator)
                try putInList(textView, list, formats: [format])
                let markdown: String = draft.text
                coordinator.writeListStarts(in: textView)
                Self.spin()
                textView.undoManager?.undo()
                XCTAssertEqual(textView.string, list)

                let newline: Int = (list as NSString).range(of: "\n").location
                textView.setSelectedRange(NSRange(location: newline + 1, length: 0))
                textView.deleteBackward(nil)
                Self.spin()
                XCTAssertEqual(textView.string, list.replacingOccurrences(of: "\n", with: ""))
                XCTAssertEqual(draft.text, joined)

                textView.undoManager?.undo()
                XCTAssertEqual(textView.string, list)
                XCTAssertEqual(draft.text, markdown)
                textView.undoManager?.redo()
                XCTAssertEqual(draft.text, joined)
                coordinator.writeListStarts(in: textView)
                Self.spin()
                XCTAssertEqual(textView.string, joined)
            }
        }
    }

    /// The start of a list line that was edited stays as it was left.
    func testAnEditedListStartStays() throws {
        let draft: Draft = Draft(text: "@")
        let textView: MarkdownEditor.MarkdownTextView = try editor(draft)
        try putInList(textView)
        textView.insertText("0", replacementRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(draft.text, "\t10.\tIs the pond open?\n2. Can we go by bus?")
    }

    /// Zen's larger body scales the heading (22 at 18) and the code (17 at 18).
    func testFontsScaleWithTheBody() {
        let zen: NSFont = Typography.zenEditorFont()
        XCTAssertEqual(MarkdownEditor.font(for: .heading, body: zen).pointSize, 22)
        XCTAssertEqual(MarkdownEditor.font(for: .code, body: zen).pointSize, 17)
        XCTAssertEqual(MarkdownEditor.font(for: .table, body: zen).pointSize, 17)
        XCTAssertEqual(MarkdownEditor.font(for: .bold, body: zen).pointSize, 18)
        XCTAssertEqual(MarkdownEditor.font(for: [], body: zen), zen)
        let both: NSFont = MarkdownEditor.font(for: [.bold, .italic], body: zen)
        XCTAssertTrue(both.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertTrue(isSemibold(both))
        XCTAssertTrue(isSemibold(MarkdownEditor.font(for: [.heading, .italic], body: zen)))
    }

    /// Typing restyles the paragraph: closing a bold pair makes the word
    /// semibold, and text typed after it is body text again.
    func testTypingRestylesAndKeepsBodyTypingAttributes() throws {
        let draft: Draft = Draft(text: "first line\nsay **hi")
        let textView: MarkdownEditor.MarkdownTextView = try editor(draft)
        XCTAssertTrue(textView.window?.makeFirstResponder(textView) ?? false)
        let body: NSFont = Typography.messageEditorFont()
        XCTAssertEqual(try font(at: "hi", in: textView), body)

        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.insertText("**", replacementRange: textView.selectedRange())
        XCTAssertTrue(isSemibold(try font(at: "hi", in: textView)))
        XCTAssertEqual(textView.typingAttributes[.font] as? NSFont, body)

        textView.insertText(" there", replacementRange: textView.selectedRange())
        XCTAssertEqual(try font(at: " there", in: textView), body)
        XCTAssertEqual(textView.string, "first line\nsay **hi** there")
        XCTAssertEqual(draft.reported.last, "first line\nsay **hi** there")

        // The cursor inside the bold word still types with the body's attributes.
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).range(of: "hi").location + 1, length: 0))
        XCTAssertEqual(textView.typingAttributes[.font] as? NSFont, body)
        XCTAssertNil(textView.typingAttributes[.strikethroughStyle])
    }

    /// An edit touches the fonts of its own paragraph only; opening a fence
    /// restyles the lines after it.
    func testRestyleIsLimitedToTheEditedParagraph() throws {
        let textView: MarkdownEditor.MarkdownTextView = try editor(Draft(text: "one **b**\ntwo\nthree"))
        let storage: NSTextStorage = try XCTUnwrap(textView.textStorage)
        // A stray font on another paragraph shows whether that paragraph was restyled.
        let stray: NSFont = NSFont.systemFont(ofSize: 31)
        let third: NSRange = (textView.string as NSString).range(of: "three")
        storage.addAttribute(.font, value: stray, range: third)

        textView.setSelectedRange(NSRange(location: (textView.string as NSString).range(of: "two").location, length: 0))
        textView.insertText("x", replacementRange: textView.selectedRange())
        XCTAssertEqual(try font(at: "three", in: textView), stray, "another paragraph is left alone")
        XCTAssertTrue(isSemibold(try font(at: "b**", in: textView)))

        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("```\n", replacementRange: textView.selectedRange())
        XCTAssertEqual(try font(at: "three", in: textView).pointSize, 13, "an opened fence reaches the last line")
        XCTAssertEqual(try font(at: "b**", in: textView).pointSize, 13)
    }

    /// Pasting puts plain text in, styled by the scan and nothing else.
    func testPasteStaysPlain() throws {
        let draft: Draft = Draft(text: "")
        let textView: MarkdownEditor.MarkdownTextView = try editor(draft)
        XCTAssertTrue(textView.window?.makeFirstResponder(textView) ?? false)
        let board: NSPasteboard = NSPasteboard.general
        let saved: [NSPasteboardItem] = Self.copyItems(of: board)
        defer {
            board.clearContents()
            board.writeObjects(saved)
        }
        let rich: NSAttributedString = NSAttributedString(
            string: "pasted *text*", attributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.red])
        board.clearContents()
        board.writeObjects([rich])
        textView.paste(nil)
        XCTAssertEqual(textView.string, "pasted *text*")
        XCTAssertEqual(try font(at: "pasted", in: textView), Typography.messageEditorFont())
        XCTAssertTrue(try font(at: "text", in: textView).fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertEqual(try font(at: "text", in: textView).pointSize, 14)
    }

    /// A toolbar request formats the selection as one edit, gives the editor
    /// the keyboard, and one undo takes it back.
    func testFormatRequestIsOneUndoableEdit() throws {
        let draft: Draft = Draft(text: "say hello twice")
        let textView: MarkdownEditor.MarkdownTextView = try editor(draft)
        let field: NSTextField = try XCTUnwrap(Self.first(NSTextField.self, in: textView.window?.contentView))
        textView.setSelectedRange((draft.text as NSString).range(of: "hello"))
        XCTAssertTrue(textView.window?.makeFirstResponder(field) ?? false)

        draft.request = MarkdownFormatRequest(format: .bold, id: 1)
        Self.spin()
        XCTAssertEqual(textView.string, "say **hello** twice")
        XCTAssertEqual(draft.text, "say **hello** twice")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 6, length: 5))
        XCTAssertTrue(textView.window?.firstResponder === textView, "the editor has the keyboard")
        XCTAssertTrue(isSemibold(try font(at: "hello", in: textView)))

        // The same request again (a re-render) does nothing; a new id toggles it off.
        Self.spin()
        XCTAssertEqual(textView.string, "say **hello** twice")
        draft.request = MarkdownFormatRequest(format: .bold, id: 2)
        Self.spin()
        XCTAssertEqual(textView.string, "say hello twice")
        XCTAssertEqual(try font(at: "hello", in: textView), Typography.messageEditorFont())

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "say **hello** twice")
        XCTAssertTrue(isSemibold(try font(at: "hello", in: textView)), "undo restyles")
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "say hello twice")
        XCTAssertEqual(draft.text, "say hello twice")
    }

    /// `⌘B`, `⌘I` and `⌘K` format while the editor has the keyboard, and only then.
    func testShortcutsFormatTheSelection() throws {
        let draft: Draft = Draft(text: "word")
        let textView: MarkdownEditor.MarkdownTextView = try editor(draft)
        let field: NSTextField = try XCTUnwrap(Self.first(NSTextField.self, in: textView.window?.contentView))
        textView.setSelectedRange(NSRange(location: 0, length: 4))

        XCTAssertTrue(textView.window?.makeFirstResponder(field) ?? false)
        XCTAssertFalse(textView.performKeyEquivalent(with: try Self.commandKey("b", in: textView)))
        XCTAssertEqual(textView.string, "word", "not while a field has the keyboard")

        XCTAssertTrue(textView.window?.makeFirstResponder(textView) ?? false)
        textView.setSelectedRange(NSRange(location: 0, length: 4))
        XCTAssertTrue(textView.performKeyEquivalent(with: try Self.commandKey("b", in: textView)))
        XCTAssertEqual(textView.string, "**word**")
        XCTAssertTrue(textView.performKeyEquivalent(with: try Self.commandKey("i", in: textView)))
        XCTAssertEqual(textView.string, "***word***")
        XCTAssertTrue(textView.performKeyEquivalent(with: try Self.commandKey("k", in: textView)))
        XCTAssertEqual(textView.string, "***[word](url)***")
        XCTAssertEqual((textView.string as NSString).substring(with: textView.selectedRange()), "url")
        XCTAssertFalse(textView.performKeyEquivalent(with: try Self.commandKey("j", in: textView)))
    }

    /// Without `stylesMarkdown` (the quick reply, the signature editor) the
    /// text keeps one font and the shortcuts are not taken.
    func testPlainEditorIsUnchanged() throws {
        let textView: MarkdownEditor.MarkdownTextView = try editor(Draft(text: "## Title **bold**"), styles: false)
        XCTAssertEqual(try font(at: "Title", in: textView), Typography.messageEditorFont())
        XCTAssertEqual(try font(at: "bold", in: textView), Typography.messageEditorFont())
        XCTAssertTrue(textView.window?.makeFirstResponder(textView) ?? false)
        textView.setSelectedRange(NSRange(location: 3, length: 5))
        XCTAssertFalse(textView.performKeyEquivalent(with: try Self.commandKey("b", in: textView)))
        XCTAssertEqual(textView.string, "## Title **bold**")
    }

    /// A long draft (900 lines) restyles one paragraph per keystroke quickly,
    /// in an unoptimised build too. What counts is this thread's computing
    /// time: other processes on a busy Mac do not slow it down.
    func testTypingInALongDraftIsFast() throws {
        let paragraph: String = "Some **bold** and *italic* text with `code` and ~~struck~~ words.\n## Heading\n| a | b |\n"
        let textView: MarkdownEditor.MarkdownTextView = try editor(Draft(text: String(repeating: paragraph, count: 300)))
        textView.setSelectedRange(NSRange(location: 10, length: 0))
        let started: UInt64 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for _ in 0..<20 {
            textView.insertText("x", replacementRange: textView.selectedRange())
        }
        let perKey: TimeInterval = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e9 / 20
        XCTAssertLessThan(perKey, 0.05, "900 lines: \(perKey * 1000) ms per keystroke")
        print("900 lines: \(perKey * 1000) ms per keystroke")
    }

    /// A Command key press for the editor's window.
    ///
    /// - Parameters:
    ///   - key: The letter.
    ///   - textView: The editor.
    /// - Returns: The event.
    private static func commandKey(_ key: String, in textView: NSTextView) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                windowNumber: textView.window?.windowNumber ?? 0, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
    }

    /// Copies of a pasteboard's items, to put back after a test.
    ///
    /// - Parameter board: The pasteboard.
    /// - Returns: The copies.
    private static func copyItems(of board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy: NSPasteboardItem = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }

    /// Let SwiftUI update and the main queue run.
    private static func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    /// The first subview of a type, depth first.
    ///
    /// - Parameters:
    ///   - type: The view type.
    ///   - view: The root.
    /// - Returns: The view, or `nil`.
    private static func first<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else {
            return nil
        }
        if let match = view as? T {
            return match
        }
        for subview in view.subviews {
            if let match = first(type, in: subview) {
                return match
            }
        }
        return nil
    }
}
