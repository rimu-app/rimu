import XCTest
@testable import RimuUI

/// Tests for `MarkdownFormatting`: inline wraps, line prefixes, links, tables
/// and UTF-16 handling.
///
/// Inputs and expectations are written with markers: `«` and `»` surround the
/// selection, and a single `¦` is a caret.
final class MarkdownFormattingTests: XCTestCase {
    // MARK: - Helpers

    /// Splits a marked string into plain text and the marked selection.
    ///
    /// - Parameter marked: Text holding `«…»` around a selection or one `¦` for a caret.
    /// - Returns: The text without markers and the UTF-16 selection.
    private func parse(_ marked: String) -> (text: String, selection: NSRange) {
        let source: NSString = marked as NSString
        let caret: NSRange = source.range(of: "¦")
        if caret.location != NSNotFound {
            let text: String = source.replacingCharacters(in: caret, with: "")
            return (text, NSRange(location: caret.location, length: 0))
        }
        let open: NSRange = source.range(of: "«")
        let close: NSRange = source.range(of: "»")
        var text: NSString = source.replacingCharacters(in: close, with: "") as NSString
        text = text.replacingCharacters(in: open, with: "") as NSString
        return (text as String, NSRange(location: open.location, length: close.location - open.location - 1))
    }

    /// Writes an edit back as a marked string.
    ///
    /// - Parameter edit: The edit.
    /// - Returns: The text with `«…»` around the selection, or `¦` for a caret.
    private func mark(_ edit: MarkdownEdit) -> String {
        let text: NSString = edit.text as NSString
        let range: NSRange = edit.selection
        if range.length == 0 {
            return text.replacingCharacters(in: range, with: "¦")
        }
        let inner: String = text.substring(with: range)
        return text.replacingCharacters(in: range, with: "«" + inner + "»")
    }

    /// Applies a format to a marked input and returns the marked result.
    ///
    /// - Parameters:
    ///   - format: The format to apply.
    ///   - input: The marked input.
    /// - Returns: The marked result.
    private func run(_ format: MarkdownFormat, _ input: String) -> String {
        let parsed: (text: String, selection: NSRange) = parse(input)
        return mark(MarkdownFormatting.apply(format, to: parsed.text, selection: parsed.selection))
    }

    /// The table block as the action inserts it.
    private let table: String = """
        | Column 1 | Column 2 | Column 3 |
        | -------- | -------- | -------- |
        |          |          |          |
        |          |          |          |

        """

    /// The table block with its first header cell marked as selected.
    private var markedTable: String {
        return table.replacingOccurrences(of: "Column 1", with: "«Column 1»")
    }

    // MARK: - Inline: wrap and unwrap

    /// Wrapping a selection puts markers around it and selects the inner text.
    func testBoldWrapsSelection() {
        XCTAssertEqual(run(.bold, "«foo»"), "**«foo»**")
        XCTAssertEqual(run(.bold, "a «foo» b"), "a **«foo»** b")
    }

    /// Each inline format wraps with its own marker.
    func testEveryInlineFormatWraps() {
        XCTAssertEqual(run(.italic, "«foo»"), "*«foo»*")
        XCTAssertEqual(run(.strikethrough, "«foo»"), "~~«foo»~~")
        XCTAssertEqual(run(.code, "«foo»"), "`«foo»`")
    }

    /// Markers right outside the selection are removed.
    func testUnwrapWithMarkersOutsideSelection() {
        XCTAssertEqual(run(.bold, "**«foo»**"), "«foo»")
        XCTAssertEqual(run(.italic, "*«foo»*"), "«foo»")
        XCTAssertEqual(run(.strikethrough, "~~«foo»~~"), "«foo»")
        XCTAssertEqual(run(.code, "`«foo»`"), "«foo»")
    }

    /// Markers at both ends of the selection itself are removed.
    func testUnwrapWithMarkersInsideSelection() {
        XCTAssertEqual(run(.bold, "«**foo**»"), "«foo»")
        XCTAssertEqual(run(.italic, "«*foo*»"), "«foo»")
        XCTAssertEqual(run(.strikethrough, "x «~~foo~~» y"), "x «foo» y")
        XCTAssertEqual(run(.code, "«`foo`»"), "«foo»")
    }

    /// A selection of only markers is not treated as wrapped.
    func testSelectionOfOnlyMarkersIsWrapped() {
        XCTAssertEqual(run(.bold, "«****»"), "**«****»**")
        XCTAssertEqual(run(.strikethrough, "«~~»"), "~~«~~»~~")
    }

    /// Leading and trailing spaces stay outside the markers.
    func testWhitespaceStaysOutsideMarkers() {
        XCTAssertEqual(run(.bold, "a« foo »b"), "a **«foo»** b")
        XCTAssertEqual(run(.italic, "«foo\n»"), "*«foo»*\n")
    }

    /// A selection of only whitespace is wrapped as it is.
    func testWhitespaceOnlySelectionIsWrapped() {
        XCTAssertEqual(run(.bold, "a«  »b"), "a**«  »**b")
    }

    /// A multi-line selection is wrapped as one span.
    func testMultiLineSelectionIsOneSpan() {
        XCTAssertEqual(run(.bold, "«a\nb»"), "**«a\nb»**")
        XCTAssertEqual(run(.bold, "**«a\nb»**"), "«a\nb»")
    }

    // MARK: - Inline: caret

    /// A caret inserts an empty pair and sits between the markers.
    func testCaretInsertsPair() {
        XCTAssertEqual(run(.bold, "ab¦cd"), "ab**¦**cd")
        XCTAssertEqual(run(.italic, "ab¦cd"), "ab*¦*cd")
        XCTAssertEqual(run(.strikethrough, "¦"), "~~¦~~")
        XCTAssertEqual(run(.code, "ab¦"), "ab`¦`")
    }

    /// A caret between an empty pair removes the pair.
    func testCaretBetweenEmptyPairRemovesIt() {
        XCTAssertEqual(run(.bold, "a**¦**b"), "a¦b")
        XCTAssertEqual(run(.italic, "a*¦*b"), "a¦b")
        XCTAssertEqual(run(.strikethrough, "a~~¦~~b"), "a¦b")
        XCTAssertEqual(run(.code, "a`¦`b"), "a¦b")
    }

    /// A caret inside a wrapped span unwraps it and keeps its character position.
    func testCaretInsideSpanUnwraps() {
        XCTAssertEqual(run(.bold, "**fo¦o**"), "fo¦o")
        XCTAssertEqual(run(.bold, "x **fo¦o** y"), "x fo¦o y")
        XCTAssertEqual(run(.italic, "*fo¦o*"), "fo¦o")
        XCTAssertEqual(run(.strikethrough, "~~fo¦o~~"), "fo¦o")
        XCTAssertEqual(run(.code, "`fo¦o`"), "fo¦o")
    }

    /// A caret right after the opening marker or right before the closing one unwraps too.
    func testCaretNextToMarkersUnwraps() {
        XCTAssertEqual(run(.bold, "**¦foo**"), "¦foo")
        XCTAssertEqual(run(.bold, "**foo¦**"), "foo¦")
        XCTAssertEqual(run(.code, "`¦foo`"), "¦foo")
    }

    /// A caret outside any span on the line inserts a new pair.
    func testCaretOutsideSpanInserts() {
        XCTAssertEqual(run(.bold, "**foo**¦"), "**foo****¦**")
        XCTAssertEqual(run(.bold, "**a** b¦ **c**"), "**a** b**¦** **c**")
        XCTAssertEqual(run(.bold, "**a**\nb¦\n**c**"), "**a**\nb**¦**\n**c**")
    }

    /// Spans are paired in order, so a caret between two spans does not unwrap them.
    func testCaretBetweenTwoSpansInserts() {
        XCTAssertEqual(run(.italic, "*a* b¦ *c*"), "*a* b*¦* *c*")
    }

    /// A bulleted list star is not an italic marker.
    func testListStarIsNotItalicMarker() {
        XCTAssertEqual(run(.italic, "* a¦ *b*"), "* a*¦* *b*")
    }

    // MARK: - Inline: star disambiguation

    /// Italic over bold markers adds a star on each side.
    func testItalicOnBoldAddsStar() {
        XCTAssertEqual(run(.italic, "**«foo»**"), "***«foo»***")
    }

    /// Italic over bold-italic markers leaves bold.
    func testItalicOnBoldItalicLeavesBold() {
        XCTAssertEqual(run(.italic, "***«foo»***"), "**«foo»**")
    }

    /// Bold over bold-italic markers leaves italic.
    func testBoldOnBoldItalicLeavesItalic() {
        XCTAssertEqual(run(.bold, "***«foo»***"), "*«foo»*")
    }

    /// Bold over italic markers adds two stars on each side.
    func testBoldOnItalicAddsStars() {
        XCTAssertEqual(run(.bold, "*«foo»*"), "***«foo»***")
    }

    /// The same rules hold when the markers are inside the selection.
    func testStarRulesInsideSelection() {
        XCTAssertEqual(run(.italic, "«**foo**»"), "*«**foo**»*")
        XCTAssertEqual(run(.italic, "«***foo***»"), "«**foo**»")
        XCTAssertEqual(run(.bold, "«***foo***»"), "«*foo*»")
    }

    /// A caret inside a bold-italic span removes only the asked marker.
    func testCaretInBoldItalicSpan() {
        XCTAssertEqual(run(.bold, "***fo¦o***"), "*fo¦o*")
        XCTAssertEqual(run(.italic, "***fo¦o***"), "**fo¦o**")
    }

    /// A caret in a bold span is not in an italic span and the other way round.
    func testCaretInBoldSpanIsNotItalic() {
        XCTAssertEqual(run(.italic, "**fo¦o**"), "**fo*¦*o**")
        XCTAssertEqual(run(.bold, "*fo¦o*"), "*fo**¦**o*")
    }

    /// Italic inside a bold span unwraps only the italic span.
    func testItalicInsideBoldSpan() {
        XCTAssertEqual(run(.italic, "**a *b¦* c**"), "**a b¦ c**")
        XCTAssertEqual(run(.bold, "**a *b* ¦c**"), "a *b* ¦c")
    }

    /// Italic and bold carets between a star pair follow the run rules.
    func testCaretBetweenStarPairs() {
        XCTAssertEqual(run(.italic, "**¦**"), "***¦***")
        XCTAssertEqual(run(.italic, "***¦***"), "**¦**")
        XCTAssertEqual(run(.bold, "*¦*"), "***¦***")
    }

    // MARK: - Lines: add, toggle

    /// A caret adds the prefix of each line format to its line.
    func testCaretAddsPrefix() {
        XCTAssertEqual(run(.bulletedList, "fo¦o"), "- fo¦o")
        XCTAssertEqual(run(.numberedList, "fo¦o"), "1. fo¦o")
        XCTAssertEqual(run(.heading, "fo¦o"), "## fo¦o")
        XCTAssertEqual(run(.quote, "fo¦o"), "> fo¦o")
    }

    /// A selection adds the prefix and then spans the whole affected line.
    func testSelectionAddsPrefixAndSelectsLines() {
        XCTAssertEqual(run(.bulletedList, "«foo»"), "«- foo»")
        XCTAssertEqual(run(.bulletedList, "a\n«b\nc»\nd"), "a\n«- b\n- c»\nd")
        XCTAssertEqual(run(.bulletedList, "a\nb«c»d\ne"), "a\n«- bcd»\ne")
    }

    /// Applying a prefix again removes it.
    func testToggleOff() {
        XCTAssertEqual(run(.bulletedList, "- fo¦o"), "fo¦o")
        XCTAssertEqual(run(.numberedList, "1. fo¦o"), "fo¦o")
        XCTAssertEqual(run(.heading, "## fo¦o"), "fo¦o")
        XCTAssertEqual(run(.quote, "> fo¦o"), "fo¦o")
        XCTAssertEqual(run(.bulletedList, "«- a\n- b»"), "«a\nb»")
        XCTAssertEqual(run(.numberedList, "«1. a\n2. b»"), "«a\nb»")
    }

    /// A line that already has the prefix keeps it while the others get it.
    func testMixedLinesAreAllPrefixed() {
        XCTAssertEqual(run(.bulletedList, "«- a\nb»"), "«- a\n- b»")
        XCTAssertEqual(run(.heading, "«## a\nb»"), "«## a\n## b»")
        XCTAssertEqual(run(.quote, "«> a\nb»"), "«> a\n> b»")
    }

    /// Blank lines inside a multi-line selection are skipped and not numbered.
    func testBlankLinesAreSkipped() {
        XCTAssertEqual(run(.numberedList, "«a\n\nb»"), "«1. a\n\n2. b»")
        XCTAssertEqual(run(.bulletedList, "«a\n  \nb»"), "«- a\n  \n- b»")
        XCTAssertEqual(run(.bulletedList, "«- a\n\n- b»"), "«a\n\nb»")
    }

    /// A lone blank line does get the prefix.
    func testOnlyBlankLineGetsPrefix() {
        XCTAssertEqual(run(.bulletedList, "¦"), "- ¦")
        XCTAssertEqual(run(.bulletedList, "a\n¦\nb"), "a\n- ¦\nb")
        XCTAssertEqual(run(.bulletedList, "  ¦"), "  - ¦")
    }

    /// Several blank lines alone change nothing.
    func testSeveralBlankLinesChangeNothing() {
        XCTAssertEqual(run(.bulletedList, "«\n\n»"), "«\n\n»")
    }

    /// A selection that ends at the start of a line leaves that line alone.
    func testSelectionEndingAtLineStartExcludesNextLine() {
        XCTAssertEqual(run(.bulletedList, "«a\n»b"), "«- a»\nb")
        XCTAssertEqual(run(.bulletedList, "«a\nb\n»c"), "«- a\n- b»\nc")
        XCTAssertEqual(run(.bulletedList, "«a\nb»\nc"), "«- a\n- b»\nc")
    }

    /// A selection that starts at the end of a line includes that line.
    func testSelectionStartingAtLineEndIncludesThatLine() {
        XCTAssertEqual(run(.bulletedList, "a«\nb»"), "«- a\n- b»")
    }

    /// Indentation stays in front of the prefix.
    func testIndentationIsPreserved() {
        XCTAssertEqual(run(.bulletedList, "  fo¦o"), "  - fo¦o")
        XCTAssertEqual(run(.numberedList, "«\ta\n\tb»"), "«\t1. a\n\t2. b»")
        XCTAssertEqual(run(.bulletedList, "  - fo¦o"), "  fo¦o")
        XCTAssertEqual(run(.quote, "  fo¦o"), "  > fo¦o")
    }

    /// A carriage return before a line feed stays at the end of its line.
    func testCarriageReturnIsPreserved() {
        XCTAssertEqual(run(.bulletedList, "«a\r\nb»"), "«- a\r\n- b»")
        XCTAssertEqual(run(.bulletedList, "«- a\r\n- b»"), "«a\r\nb»")
    }

    // MARK: - Lines: switching and numbering

    /// Switching from bullets to numbers replaces the marker and numbers the lines.
    func testBulletedToNumbered() {
        XCTAssertEqual(run(.numberedList, "«- a\n- b\n- c»"), "«1. a\n2. b\n3. c»")
        XCTAssertEqual(run(.numberedList, "«* a\n+ b»"), "«1. a\n2. b»")
    }

    /// Switching from numbers to bullets replaces the marker.
    func testNumberedToBulleted() {
        XCTAssertEqual(run(.bulletedList, "«1. a\n2. b»"), "«- a\n- b»")
        XCTAssertEqual(run(.bulletedList, "«1) a\n10. b»"), "«- a\n- b»")
    }

    /// A numbered list is renumbered over the affected lines.
    func testNumberedListIsRenumbered() {
        XCTAssertEqual(run(.numberedList, "«1. a\nb\n5. c»"), "«1. a\n2. b\n3. c»")
        XCTAssertEqual(run(.numberedList, "«3) a\n4) b\nc»"), "«1. a\n2. b\n3. c»")
        XCTAssertEqual(run(.numberedList, "x\n«a\nb»"), "x\n«1. a\n2. b»")
    }

    /// A bullet with another marker character is recognised.
    func testOtherBulletMarkersAreRecognised() {
        XCTAssertEqual(run(.bulletedList, "* fo¦o"), "fo¦o")
        XCTAssertEqual(run(.bulletedList, "+ fo¦o"), "fo¦o")
    }

    // MARK: - Lines: heading, quote, combinations

    /// A heading of another level becomes level 2, and level 2 toggles off.
    func testHeadingLevelReplacement() {
        XCTAssertEqual(run(.heading, "### fo¦o"), "## fo¦o")
        XCTAssertEqual(run(.heading, "# fo¦o"), "## fo¦o")
        XCTAssertEqual(run(.heading, "###### fo¦o"), "## fo¦o")
        XCTAssertEqual(run(.heading, "«# a\n### b»"), "«## a\n## b»")
    }

    /// Hashes without a following space or beyond level 6 are not a heading.
    func testNotAHeading() {
        XCTAssertEqual(run(.heading, "#fo¦o"), "## #fo¦o")
        XCTAssertEqual(run(.heading, "####### fo¦o"), "## ####### fo¦o")
    }

    /// A quote goes in front of a list prefix and a heading.
    func testQuoteGoesBeforeOtherPrefixes() {
        XCTAssertEqual(run(.quote, "- fo¦o"), "> - fo¦o")
        XCTAssertEqual(run(.quote, "1. fo¦o"), "> 1. fo¦o")
        XCTAssertEqual(run(.quote, "## fo¦o"), "> ## fo¦o")
    }

    /// A list or heading prefix goes after quote markers.
    func testPrefixesGoAfterQuote() {
        XCTAssertEqual(run(.bulletedList, "> fo¦o"), "> - fo¦o")
        XCTAssertEqual(run(.numberedList, "> > fo¦o"), "> > 1. fo¦o")
        XCTAssertEqual(run(.heading, "> fo¦o"), "> ## fo¦o")
        XCTAssertEqual(run(.bulletedList, "> - fo¦o"), "> fo¦o")
    }

    /// Removing a quote takes off one level only.
    func testQuoteRemovalTakesOneLevel() {
        XCTAssertEqual(run(.quote, "> > fo¦o"), "> fo¦o")
        XCTAssertEqual(run(.quote, ">fo¦o"), "fo¦o")
        XCTAssertEqual(run(.quote, "> - fo¦o"), "- fo¦o")
    }

    /// A list prefix on a heading goes before the hashes.
    func testListPrefixBeforeHeading() {
        XCTAssertEqual(run(.bulletedList, "## fo¦o"), "- ## fo¦o")
        XCTAssertEqual(run(.bulletedList, "- ## fo¦o"), "## fo¦o")
        XCTAssertEqual(run(.heading, "- ## fo¦o"), "- fo¦o")
    }

    // MARK: - Lines: caret and edge cases

    /// The caret keeps its place relative to the content.
    func testCaretKeepsPositionInContent() {
        XCTAssertEqual(run(.bulletedList, "ab¦c"), "- ab¦c")
        XCTAssertEqual(run(.bulletedList, "abc¦"), "- abc¦")
        XCTAssertEqual(run(.bulletedList, "- ab¦c"), "ab¦c")
        XCTAssertEqual(run(.heading, "a\nb¦c\nd"), "a\n## b¦c\nd")
    }

    /// A caret at the line start or inside the old prefix lands after the new prefix.
    func testCaretInPrefixMovesAfterNewPrefix() {
        XCTAssertEqual(run(.bulletedList, "¦foo"), "- ¦foo")
        XCTAssertEqual(run(.bulletedList, "¦- foo"), "¦foo")
        XCTAssertEqual(run(.bulletedList, "-¦ foo"), "¦foo")
        XCTAssertEqual(run(.heading, "#¦## foo"), "## ¦foo")
        XCTAssertEqual(run(.numberedList, "- ¦foo"), "1. ¦foo")
        XCTAssertEqual(run(.quote, "¦foo"), "> ¦foo")
    }

    /// A last line without a trailing line feed is handled.
    func testLastLineWithoutNewline() {
        XCTAssertEqual(run(.bulletedList, "a\nb¦"), "a\n- b¦")
        XCTAssertEqual(run(.numberedList, "«a\nb»"), "«1. a\n2. b»")
        XCTAssertEqual(run(.bulletedList, "a\n¦"), "a\n- ¦")
    }

    /// Empty text gets a prefix on its only line.
    func testEmptyText() {
        XCTAssertEqual(run(.bulletedList, "¦"), "- ¦")
        XCTAssertEqual(run(.numberedList, "¦"), "1. ¦")
        XCTAssertEqual(run(.heading, "¦"), "## ¦")
        XCTAssertEqual(run(.quote, "¦"), "> ¦")
    }

    // MARK: - Link

    /// A selection becomes the link text and the url is selected.
    func testLinkWithSelection() {
        XCTAssertEqual(run(.link, "see «foo» now"), "see [foo](«url») now")
    }

    /// A caret inserts a link template with its text selected.
    func testLinkWithoutSelection() {
        XCTAssertEqual(run(.link, "see ¦ now"), "see [«text»](url) now")
        XCTAssertEqual(run(.link, "¦"), "[«text»](url)")
    }

    // MARK: - Table

    /// A table at the start of an empty text has no blank line before it.
    func testTableAtStart() {
        XCTAssertEqual(run(.table, "¦"), markedTable)
    }

    /// A table in the middle of a paragraph gets blank lines on both sides.
    func testTableInMiddleOfParagraph() {
        XCTAssertEqual(run(.table, "Hello¦ world"), "Hello\n\n" + markedTable + "\n world")
    }

    /// A table after a line break gets one more line break before it.
    func testTableAfterLineBreak() {
        XCTAssertEqual(run(.table, "Hello\n¦"), "Hello\n\n" + markedTable)
        XCTAssertEqual(run(.table, "Hello\n¦World"), "Hello\n\n" + markedTable + "\nWorld")
    }

    /// A table after an existing blank line adds nothing before it.
    func testTableAfterBlankLine() {
        XCTAssertEqual(run(.table, "Hello\n\n¦"), "Hello\n\n" + markedTable)
        XCTAssertEqual(run(.table, "Hello\n\n¦World"), "Hello\n\n" + markedTable + "\nWorld")
    }

    /// A table at the end of a paragraph adds a blank line before it.
    func testTableAtEnd() {
        XCTAssertEqual(run(.table, "Intro¦"), "Intro\n\n" + markedTable)
    }

    /// Blank lines that already follow the table are not doubled.
    func testTableDoesNotPileUpBlankLines() {
        XCTAssertEqual(run(.table, "A¦\n\nB"), "A\n\n" + markedTable + "\nB")
        XCTAssertEqual(run(.table, "A\n\n¦\n\nB"), "A\n\n" + markedTable + "\nB")
    }

    /// A selection is replaced by the table.
    func testTableReplacesSelection() {
        XCTAssertEqual(run(.table, "Hello\n\n«gone»"), "Hello\n\n" + markedTable)
    }

    // MARK: - Non-ASCII

    /// Inline wraps count UTF-16 units around emoji and Cyrillic.
    func testInlineWithEmojiAndCyrillic() {
        let text: String = "😀 привет 😀"
        let edit: MarkdownEdit = MarkdownFormatting.apply(.bold, to: text, selection: NSRange(location: 3, length: 6))
        XCTAssertEqual(edit.text, "😀 **привет** 😀")
        XCTAssertEqual(edit.selection, NSRange(location: 5, length: 6))
        let back: MarkdownEdit = MarkdownFormatting.apply(.bold, to: edit.text, selection: edit.selection)
        XCTAssertEqual(back.text, text)
        XCTAssertEqual(back.selection, NSRange(location: 3, length: 6))
    }

    /// A selection that contains an emoji is wrapped whole.
    func testInlineAroundEmoji() {
        let edit: MarkdownEdit = MarkdownFormatting.apply(.italic, to: "a😀b", selection: NSRange(location: 1, length: 2))
        XCTAssertEqual(edit.text, "a*😀*b")
        XCTAssertEqual(edit.selection, NSRange(location: 2, length: 2))
    }

    /// A caret after an emoji unwraps a span with exact UTF-16 positions.
    func testCaretUnwrapAfterEmoji() {
        let edit: MarkdownEdit = MarkdownFormatting.apply(.bold, to: "😀 **😀ж**", selection: NSRange(location: 8, length: 0))
        XCTAssertEqual(edit.text, "😀 😀ж")
        XCTAssertEqual(edit.selection, NSRange(location: 6, length: 0))
    }

    /// A caret insertion after an emoji lands at the right UTF-16 offset.
    func testCaretInsertAfterEmoji() {
        let edit: MarkdownEdit = MarkdownFormatting.apply(.code, to: "😀😀", selection: NSRange(location: 2, length: 0))
        XCTAssertEqual(edit.text, "😀``😀")
        XCTAssertEqual(edit.selection, NSRange(location: 3, length: 0))
    }

    /// Line prefixes shift the caret and selection by UTF-16 units.
    func testLinePrefixWithEmoji() {
        let caret: MarkdownEdit = MarkdownFormatting.apply(.bulletedList, to: "😀 привет", selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(caret.text, "- 😀 привет")
        XCTAssertEqual(caret.selection, NSRange(location: 7, length: 0))
        let span: MarkdownEdit = MarkdownFormatting.apply(.heading, to: "😀 x\nпривет", selection: NSRange(location: 1, length: 8))
        XCTAssertEqual(span.text, "## 😀 x\n## привет")
        XCTAssertEqual(span.selection, NSRange(location: 0, length: 17))
    }

    /// A selection edge inside a surrogate pair moves to the pair's edge.
    func testSelectionInsideSurrogatePairIsMoved() {
        let edit: MarkdownEdit = MarkdownFormatting.apply(.bold, to: "a😀b", selection: NSRange(location: 2, length: 1))
        XCTAssertEqual(edit.text, "a**😀**b")
        XCTAssertEqual(edit.selection, NSRange(location: 3, length: 2))
    }

    /// Combining marks and CJK text are kept intact.
    func testCombiningMarksAndCJK() {
        let text: String = "e\u{301}日本語"
        let edit: MarkdownEdit = MarkdownFormatting.apply(.strikethrough, to: text, selection: NSRange(location: 2, length: 3))
        XCTAssertEqual(edit.text, "e\u{301}~~日本語~~")
        XCTAssertEqual(edit.selection, NSRange(location: 4, length: 3))
    }

    /// A link around emoji text selects the url at the right offset.
    func testLinkWithEmoji() {
        let edit: MarkdownEdit = MarkdownFormatting.apply(.link, to: "😀 a", selection: NSRange(location: 0, length: 4))
        XCTAssertEqual(edit.text, "[😀 a](url)")
        XCTAssertEqual(edit.selection, NSRange(location: 7, length: 3))
    }

    /// A table after an emoji selects the first cell at the right offset.
    func testTableAfterEmoji() {
        let edit: MarkdownEdit = MarkdownFormatting.apply(.table, to: "😀", selection: NSRange(location: 2, length: 0))
        XCTAssertEqual(edit.selection, NSRange(location: 2 + 2 + 2, length: 8))
        XCTAssertEqual((edit.text as NSString).substring(with: edit.selection), "Column 1")
    }

    // MARK: - Robustness

    /// Every format keeps the selection inside the text for odd inputs.
    func testEveryFormatKeepsSelectionInBounds() {
        let inputs: [(String, NSRange)] = [
            ("", NSRange(location: 0, length: 0)),
            ("", NSRange(location: 5, length: 3)),
            ("abc", NSRange(location: 5, length: 10)),
            ("abc", NSRange(location: -3, length: 2)),
            ("abc", NSRange(location: 1, length: -4)),
            ("abc", NSRange(location: NSNotFound, length: 0)),
            ("abc", NSRange(location: 3, length: 0)),
            ("a\nb", NSRange(location: 1, length: 1)),
            ("a\r\nb\r\n", NSRange(location: 0, length: 6)),
            ("😀", NSRange(location: 1, length: 0)),
            ("😀 x", NSRange(location: 1, length: 2)),
            ("**a**\n- b\n> c", NSRange(location: 2, length: 9)),
            ("\n\n", NSRange(location: 0, length: 2)),
        ]
        for format in MarkdownFormat.allCases {
            for (text, selection) in inputs {
                let edit: MarkdownEdit = MarkdownFormatting.apply(format, to: text, selection: selection)
                let length: Int = (edit.text as NSString).length
                XCTAssertGreaterThanOrEqual(edit.selection.location, 0, "\(format) \(text.debugDescription)")
                XCTAssertLessThanOrEqual(NSMaxRange(edit.selection), length, "\(format) \(text.debugDescription)")
            }
        }
    }

    /// Applying an inline format twice to a non-empty selection restores text and selection.
    func testInlineFormatTwiceRestoresOriginal() {
        let inputs: [String] = [
            "«foo»",
            "a «foo bar» b",
            "«a\nb»",
            "😀 «привет»",
            "*«foo»*",
            "**«foo»**",
            "`«x»` y",
        ]
        let inlineFormats: [MarkdownFormat] = [.bold, .italic, .strikethrough, .code]
        for format in inlineFormats {
            for input in inputs {
                let parsed: (text: String, selection: NSRange) = parse(input)
                let once: MarkdownEdit = MarkdownFormatting.apply(format, to: parsed.text, selection: parsed.selection)
                let twice: MarkdownEdit = MarkdownFormatting.apply(format, to: once.text, selection: once.selection)
                XCTAssertEqual(twice.text, parsed.text, "\(format) \(input)")
                XCTAssertEqual(twice.selection, parsed.selection, "\(format) \(input)")
            }
        }
    }

    /// Applying a line format twice to a plain line restores the text.
    func testLineFormatTwiceRestoresText() {
        let lineFormats: [MarkdownFormat] = [.heading, .quote, .bulletedList, .numberedList]
        for format in lineFormats {
            let once: MarkdownEdit = MarkdownFormatting.apply(format, to: "a\nb", selection: NSRange(location: 0, length: 3))
            let twice: MarkdownEdit = MarkdownFormatting.apply(format, to: once.text, selection: once.selection)
            XCTAssertEqual(twice.text, "a\nb", "\(format)")
        }
    }
}
