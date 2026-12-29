import AppKit

// Styled Markdown and the formatting actions of `MarkdownEditor`.
//
// The fonts are attributes of the text storage (temporary layout attributes
// cannot change a font). They never reach the draft: the editor reports and
// saves `NSTextView.string`, pasting stays plain text, and the typing
// attributes are always the body's, so new text starts as body text and gets
// its style from the scan after the edit.

extension MarkdownEditor {
    /// The font for a style, from the body font: tables and code in the
    /// monospaced font one point smaller (JetBrains Mono when installed);
    /// otherwise the system font, semibold for bold and headings, italic for
    /// italic, and 17 pt per 14 pt of body for a heading line.
    ///
    /// - Parameters:
    ///   - style: The style (must not be empty to differ from the body).
    ///   - body: The body font.
    /// - Returns: The font.
    static func font(for style: MarkdownTextStyle, body: NSFont) -> NSFont {
        let size: CGFloat = body.pointSize
        if style.contains(.table) || style.contains(.code) {
            return NSFont(name: "JetBrainsMono-Regular", size: size - 1)
                ?? .monospacedSystemFont(ofSize: size - 1, weight: .regular)
        }
        let isHeading: Bool = style.contains(.heading)
        let isSemibold: Bool = isHeading || style.contains(.bold)
        let isItalic: Bool = style.contains(.italic)
        guard isSemibold || isItalic else {
            return body
        }
        let styledSize: CGFloat = isHeading ? (size * 17 / 14).rounded() : size
        let upright: NSFont = NSFont.systemFont(ofSize: styledSize, weight: isSemibold ? .semibold : .regular)
        return isItalic ? NSFontManager.shared.convert(upright, toHaveTrait: .italicFontMask) : upright
    }

    /// Give a part of the text its look: the body's font, colour and line
    /// height, then the font and strikethrough of each styled run that
    /// reaches into the part. The body's go on again after every edit, as
    /// Writing Tools put in text with a line height of its own.
    ///
    /// - Parameters:
    ///   - runs: The styled runs of the whole text, sorted.
    ///   - range: The part to restyle.
    ///   - textView: The text view.
    ///   - font: The body font.
    ///   - lineHeight: The fixed line height.
    static func applyStyles(
        _ runs: [MarkdownStyleRun], in range: NSRange, to textView: NSTextView, font: NSFont, lineHeight: CGFloat
    ) {
        guard let storage = textView.textStorage, range.length > 0, NSMaxRange(range) <= storage.length else {
            return
        }
        storage.beginEditing()
        storage.addAttributes(bodyAttributes(font: font, lineHeight: lineHeight), range: range)
        storage.removeAttribute(.strikethroughStyle, range: range)
        for run in runs {
            if run.range.location >= NSMaxRange(range) {
                break
            }
            let part: NSRange = NSIntersectionRange(run.range, range)
            guard part.length > 0 else {
                continue
            }
            storage.addAttribute(.font, value: Self.font(for: run.style, body: font), range: part)
            if run.style.contains(.strikethrough) {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: part)
            }
        }
        storage.endEditing()
    }
}

extension MarkdownEditor.Coordinator {
    /// Restyle after an edit or a change of font, theme or text: the look
    /// of the edited paragraphs (of everything when asked, when the edit is
    /// unknown, or when it opened or closed a fenced block), then the token
    /// and marker colours of the same part. Without `stylesMarkdown` the
    /// paragraphs look like the body, and the colours are those of the
    /// whole text. Last, the chips of inline images
    /// (see `MarkdownEditorImageSize.swift`).
    /// Skipped while an input method has marked text; the edit is kept and
    /// styled when it commits.
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - everything: Whether to restyle the whole text.
    func restyle(_ textView: NSTextView, everything: Bool) {
        guard !textView.hasMarkedText() else {
            return
        }
        defer {
            // After the fonts: a chip's place depends on them.
            (textView as? MarkdownEditor.MarkdownTextView)?.updateImageTokens()
        }
        let text: String = textView.string
        let edited: NSRange? = everything ? nil : editedRange
        guard stylesMarkdown else {
            let range: NSRange = MarkdownStyles.restyleRange(in: text, edited: edited, fencesChanged: false)
            MarkdownEditor.applyStyles([], in: range, to: textView, font: font, lineHeight: lineHeight)
            editedRange = nil
            styledFences = nil
            MarkdownEditor.styleTokens(in: textView)
            return
        }
        let styling: MarkdownStyling = MarkdownStyles.styling(of: text)
        let range: NSRange = MarkdownStyles.restyleRange(
            in: text, edited: edited, fencesChanged: styledFences != styling.fenceDelimiters)
        MarkdownEditor.applyStyles(styling.runs, in: range, to: textView, font: font, lineHeight: lineHeight)
        editedRange = nil
        styledFences = styling.fenceDelimiters
        MarkdownEditor.styleTokens(in: textView, markers: styling.markers, part: range)
    }

    /// Note which characters an edit touched, for the next restyle. A second
    /// edit before that restyle widens the range to cover both.
    ///
    /// - Parameters:
    ///   - textStorage: The text storage.
    ///   - editedMask: What changed (characters, attributes or both).
    ///   - editedRange: The changed range, in the text after the edit.
    ///   - delta: The change in length.
    nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else {
            return
        }
        // The chips' references moved: the layout reads them anew before it makes glyphs.
        (textStorage.layoutManagers.first?.delegate as? ImageTokenLayout)?.needsReferences = true
        // AppKit edits a text view's storage on the main thread.
        MainActor.assumeIsolated {
            vim?.charactersChanged(in: editedRange, delta: delta)
            if let earlier = self.editedRange {
                // The earlier range is in the text before this edit: move its end by the change.
                let end: Int = max(NSMaxRange(earlier) + delta, NSMaxRange(editedRange))
                let start: Int = min(earlier.location, editedRange.location)
                self.editedRange = NSRange(location: start, length: max(end - start, 0))
            } else {
                self.editedRange = editedRange
            }
        }
    }

    /// Keep the cursor and the ends of a selection out of the inside of an
    /// image chip: the chip is one piece.
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - oldSelectedCharRange: The selection before.
    ///   - newSelectedCharRange: The selection AppKit proposes.
    /// - Returns: The selection, moved past or widened over a chip it ended in.
    func textView(
        _ textView: NSTextView, willChangeSelectionFromCharacterRange oldSelectedCharRange: NSRange,
        toCharacterRange newSelectedCharRange: NSRange
    ) -> NSRange {
        guard let editor = textView as? MarkdownEditor.MarkdownTextView else {
            return newSelectedCharRange
        }
        return ImageTokenLayout.selection(
            newSelectedCharRange, from: oldSelectedCharRange, chips: editor.imageTokenReferences().map(\.range))
    }

    /// Keep the typing attributes the body's: text typed after a bold word
    /// or a heading starts as body text (the scan styles it if it belongs).
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - oldTypingAttributes: The attributes before.
    ///   - newTypingAttributes: The attributes AppKit proposes (those of the text before the cursor).
    /// - Returns: The body attributes, or AppKit's own without `stylesMarkdown`.
    func textView(
        _ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any],
        toAttributes newTypingAttributes: [NSAttributedString.Key: Any]
    ) -> [NSAttributedString.Key: Any] {
        guard stylesMarkdown else {
            return newTypingAttributes
        }
        return MarkdownEditor.bodyAttributes(font: font, lineHeight: lineHeight)
    }
}

extension MarkdownEditor.MarkdownTextView {
    /// Apply a formatting action to the selection as one undoable edit
    /// (see `MarkdownFormatting`), then select what the action says.
    /// Nothing happens while an input method has marked text.
    ///
    /// - Parameter format: The action.
    func applyFormat(_ format: MarkdownFormat) {
        guard formatsMarkdown, !hasMarkedText() else {
            return
        }
        let edit: MarkdownEdit = MarkdownFormatting.apply(format, to: string, selection: selectedRange())
        if let change = TextReplacement.between(string, edit.text) {
            guard shouldChangeText(in: change.range, replacementString: change.replacement) else {
                return
            }
            textStorage?.replaceCharacters(in: change.range, with: change.replacement)
            undoManager?.setActionName(format.title)
            didChangeText()
        }
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
    }
}
