import AppKit
import RimuCore

// Lists that Writing Tools put into the text of a message. They come as rich
// text lists, with tabs around the bullets and numbers, which Markdown reads
// as code. The draft gets the lines with Markdown markers (`TextListMarkers`)
// at once, with a blank line between a list and the text around it, which
// Markdown would take into the list. The text view gets them when Writing Tools are done: "Show
// Original" no longer works after an edit that is not theirs.

extension NSAttributedString.Key {
    /// On the start of a list line: a `MarkdownListStart`.
    static let markdownListStart: NSAttributedString.Key = NSAttributedString.Key("RimuMarkdownListStart")
}

/// The start of a rich text list's line, up to its text.
private struct MarkdownListStart: Hashable {
    /// The start as it was put in, or as it was written.
    let original: String
    /// The lists the line is in, the outermost first: whether each is numbered.
    let levels: [Bool]
    /// Whether it is Markdown already: an inner line, indented again when
    /// its outer line arrives later.
    let isWritten: Bool
}

/// A change that makes rich text lists Markdown.
private struct ListEdit {
    /// What to replace; empty to insert there.
    let range: NSRange
    /// What to put there.
    let markdown: String
    /// For the marker of an inner line: what to note on it.
    var note: MarkdownListStart?
}

extension MarkdownEditor.Coordinator {
    /// The text for the draft: the text view's, with Markdown at the start
    /// of the list lines that still have tabs there and blank lines around
    /// the list.
    ///
    /// - Parameter textView: The text view.
    /// - Returns: The Markdown.
    func markdown(of textView: NSTextView) -> String {
        let edits: [ListEdit] = listEdits(in: textView)
        guard !edits.isEmpty else {
            return textView.string
        }
        return Self.text(textView.string, with: edits)
    }

    /// A text with some of its ranges replaced.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - edits: The ranges, in text order, and what to put there.
    /// - Returns: The new text.
    private static func text(_ text: String, with edits: [ListEdit]) -> String {
        let result: NSMutableString = NSMutableString(string: text)
        for edit in edits.reversed() {
            result.replaceCharacters(in: edit.range, with: edit.markdown)
        }
        return result as String
    }

    /// Find the lines of rich text lists among the edited ones, before the
    /// restyle takes their paragraph style, and note which lists they are in
    /// (`markdownListStart`).
    ///
    /// - Parameter textView: The text view, just edited.
    func noteTextLists(in textView: NSTextView) {
        guard let storage = textView.textStorage, let editedRange else {
            return
        }
        let text: NSString = textView.string as NSString
        let edited: NSRange = MarkdownStyles.restyleRange(in: textView.string, edited: editedRange, fencesChanged: false)
        var location: Int = edited.location
        while location < NSMaxRange(edited) {
            let line: NSRange = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let style: NSParagraphStyle? =
                storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            guard let levels = style?.textLists.map(\.isOrdered), !levels.isEmpty else {
                continue
            }
            var markers: TextListMarkers = TextListMarkers()
            if let start = markers.next(text.substring(with: line), levels: levels) {
                let range: NSRange = NSRange(location: line.location, length: start.length)
                storage.addAttribute(
                    .markdownListStart, value: MarkdownListStart(original: text.substring(with: range), levels: levels, isWritten: false),
                    range: range)
            }
        }
    }

    /// Writing Tools are done with the text: write the list lines as Markdown.
    ///
    /// - Parameter textView: The text view.
    @available(macOS 15.0, *)
    func textViewWritingToolsDidEnd(_ textView: NSTextView) {
        // On the next turn: they may still be putting their own things away.
        DispatchQueue.main.async { [weak self, weak textView] in
            MainActor.assumeIsolated {
                if let self, let textView {
                    self.writeListStarts(in: textView)
                }
            }
        }
    }

    /// Write the Markdown in place of the starts found by `noteTextLists`,
    /// and the blank lines around the list, as one edit that can be undone.
    ///
    /// - Parameter textView: The text view.
    func writeListStarts(in textView: NSTextView) {
        let edits: [ListEdit] = listEdits(in: textView)
        guard let storage = textView.textStorage, !edits.isEmpty,
            textView.shouldChangeText(
                inRanges: edits.map { NSValue(range: $0.range) }, replacementStrings: edits.map(\.markdown))
        else {
            return
        }
        let body: [NSAttributedString.Key: Any] = MarkdownEditor.bodyAttributes(font: font, lineHeight: lineHeight)
        storage.beginEditing()
        for edit in edits.reversed() {
            let markdown: NSMutableAttributedString = NSMutableAttributedString(string: edit.markdown, attributes: body)
            if let note = edit.note {
                let length: Int = (note.original as NSString).length
                markdown.addAttribute(
                    .markdownListStart, value: note, range: NSRange(location: markdown.length - length, length: length))
            }
            storage.replaceCharacters(in: edit.range, with: markdown)
        }
        storage.endEditing()
        textView.didChangeText()
    }

    /// What makes the rich text lists Markdown, in text order: a marker in
    /// place of each start, and a blank line where a list touches a line
    /// that is not an item. A line's indent follows the lines it is in, also
    /// when those came in an earlier edit, or come later than the line.
    ///
    /// - Parameter textView: The text view.
    /// - Returns: The edits; none when no line waits for its Markdown.
    private func listEdits(in textView: NSTextView) -> [ListEdit] {
        let starts: [(range: NSRange, start: MarkdownListStart)] = listStarts(in: textView)
        guard starts.contains(where: { !$0.start.isWritten }) else {
            return []
        }
        let text: NSString = textView.string as NSString
        var edits: [ListEdit] = []
        /// Whether a blank line belongs between a list and the line beside it at a place.
        func needsBlank(at location: Int) -> Bool {
            let range: NSRange = text.paragraphRange(for: NSRange(location: location, length: 0))
            let line: String = text.substring(with: range)
            return !TextListMarkers.isBlank(line)
                && !TextListMarkers.isItem(line, after: Self.text(text.substring(to: range.location), with: edits))
        }
        var markers: TextListMarkers = TextListMarkers()
        // Up to where `markers` has gone, and whether it is in a line put in now.
        var position: Int = 0
        var isListNew: Bool = false
        // Where the markers put in now are in the new text, and how much longer that is so far.
        var putIn: Set<Int> = []
        var growth: Int = 0
        for (index, found) in starts.enumerated() {
            let location: Int = found.range.location
            // A line written before stays, unless a line put in now may be the one it is in.
            if found.start.isWritten, putIn.isEmpty {
                continue
            }
            let isBesideText: Bool =
                position == 0 || !TextListMarkers.isBlank(text.substring(with: NSRange(location: position, length: location - position)))
            if isBesideText {
                let items: [OpenListItem] = openListItems(markdown: Self.text(text.substring(to: location), with: edits))
                markers = TextListMarkers(in: items)
                isListNew = items.contains { putIn.contains(Int($0.start)) }
            }
            guard isListNew || !found.start.isWritten,
                let marker = markers.next(found.start.original, levels: found.start.levels)
            else {
                continue
            }
            position = NSMaxRange(text.paragraphRange(for: found.range))
            var blank: String = ""
            if !found.start.isWritten, isBesideText, location > 0, needsBlank(at: location - 1) {
                blank = "\n"
            }
            let markdown: String = String(repeating: " ", count: marker.indent) + marker.marker
            putIn.insert(location + growth + (blank as NSString).length + marker.indent)
            if markdown != found.start.original {
                let note: MarkdownListStart? = found.start.levels.count > 1
                    ? MarkdownListStart(original: markdown, levels: found.start.levels, isWritten: true) : nil
                edits.append(ListEdit(range: found.range, markdown: blank + markdown, note: note))
                growth += (blank + markdown as NSString).length - found.range.length
            }
            guard !found.start.isWritten else {
                continue
            }
            isListNew = true
            let isLast: Bool = index + 1 == starts.count || starts[index + 1].range.location != position
            if isLast, position < text.length, needsBlank(at: position) {
                edits.append(ListEdit(range: NSRange(location: position, length: 0), markdown: "\n"))
                growth += 1
            }
        }
        return edits
    }

    /// The starts of list lines that are to become Markdown, in text order.
    /// One that was edited since stays as it was left, and so does one that
    /// is no longer at the start of a line.
    ///
    /// - Parameter textView: The text view.
    /// - Returns: Their ranges and what was noted for each.
    private func listStarts(in textView: NSTextView) -> [(range: NSRange, start: MarkdownListStart)] {
        guard let storage = textView.textStorage else {
            return []
        }
        let text: NSString = storage.string as NSString
        var starts: [(range: NSRange, start: MarkdownListStart)] = []
        storage.enumerateAttribute(.markdownListStart, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            // Two equal starts side by side, of joined empty items, are one range.
            guard let start = value as? MarkdownListStart, text.substring(with: range).hasPrefix(start.original),
                text.paragraphRange(for: NSRange(location: range.location, length: 0)).location == range.location
            else {
                return
            }
            starts.append((NSRange(location: range.location, length: (start.original as NSString).length), start))
        }
        return starts
    }
}
