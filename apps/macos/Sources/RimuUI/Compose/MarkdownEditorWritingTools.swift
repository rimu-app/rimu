import AppKit

// Lists that Writing Tools put into the text of a message. They come as rich
// text lists, with tabs around the bullets and numbers, which Markdown reads
// as code. The draft gets the lines with Markdown markers (`TextListMarkers`)
// at once. The text view gets them when Writing Tools are done: "Show
// Original" no longer works after an edit that is not theirs.

extension NSAttributedString.Key {
    /// On the start of a list line: a `MarkdownListStart`.
    static let markdownListStart: NSAttributedString.Key = NSAttributedString.Key("RimuMarkdownListStart")
}

/// The start of a rich text list's line, up to its text.
private struct MarkdownListStart: Hashable {
    /// The start as it was put in.
    let original: String
    /// The Markdown to write in its place.
    let markdown: String
}

extension MarkdownEditor.Coordinator {
    /// The text for the draft: the text view's, with Markdown at the start
    /// of the list lines that still have tabs there.
    ///
    /// - Parameter textView: The text view.
    /// - Returns: The Markdown.
    func markdown(of textView: NSTextView) -> String {
        let starts: [(range: NSRange, markdown: String)] = listStarts(in: textView)
        guard !starts.isEmpty else {
            return textView.string
        }
        let text: NSMutableString = NSMutableString(string: textView.string)
        for start in starts.reversed() {
            text.replaceCharacters(in: start.range, with: start.markdown)
        }
        return text as String
    }

    /// Find the lines of rich text lists among the edited ones, before the
    /// restyle takes their paragraph style, and note the Markdown for their
    /// starts (`markdownListStart`).
    ///
    /// - Parameter textView: The text view, just edited.
    func noteTextLists(in textView: NSTextView) {
        guard let storage = textView.textStorage, let editedRange else {
            return
        }
        let text: NSString = textView.string as NSString
        let edited: NSRange = MarkdownStyles.restyleRange(in: textView.string, edited: editedRange, fencesChanged: false)
        var markers: TextListMarkers = TextListMarkers()
        var location: Int = edited.location
        while location < NSMaxRange(edited) {
            let line: NSRange = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let style: NSParagraphStyle? =
                storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            guard let lists = style?.textLists, !lists.isEmpty else {
                markers = TextListMarkers()
                continue
            }
            if let start = markers.next(text.substring(with: line), levels: lists.map(\.isOrdered)) {
                let range: NSRange = NSRange(location: line.location, length: start.length)
                storage.addAttribute(
                    .markdownListStart,
                    value: MarkdownListStart(original: text.substring(with: range), markdown: start.markdown), range: range)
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
    /// as one edit that can be undone.
    ///
    /// - Parameter textView: The text view.
    func writeListStarts(in textView: NSTextView) {
        let starts: [(range: NSRange, markdown: String)] = listStarts(in: textView)
        guard let storage = textView.textStorage, !starts.isEmpty,
            textView.shouldChangeText(
                inRanges: starts.map { NSValue(range: $0.range) }, replacementStrings: starts.map(\.markdown))
        else {
            return
        }
        let body: [NSAttributedString.Key: Any] = MarkdownEditor.bodyAttributes(font: font, lineHeight: lineHeight)
        storage.beginEditing()
        for start in starts.reversed() {
            storage.replaceCharacters(in: start.range, with: NSAttributedString(string: start.markdown, attributes: body))
        }
        storage.endEditing()
        textView.didChangeText()
    }

    /// The starts of list lines that are to become Markdown, in text order.
    /// One that was edited since stays as it was left.
    ///
    /// - Parameter textView: The text view.
    /// - Returns: Their ranges and the Markdown for each.
    private func listStarts(in textView: NSTextView) -> [(range: NSRange, markdown: String)] {
        guard let storage = textView.textStorage else {
            return []
        }
        var starts: [(range: NSRange, markdown: String)] = []
        storage.enumerateAttribute(.markdownListStart, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let start = value as? MarkdownListStart, (storage.string as NSString).substring(with: range) == start.original {
                starts.append((range, start.markdown))
            }
        }
        return starts
    }
}
