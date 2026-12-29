import AppKit
import SwiftUI

/// The Markdown body editor: a plain-text `NSTextView` (the shared message
/// editor style, `Typography.messageEditorFont`), with smart quotes and
/// dashes off so Markdown stays as typed.
///
/// An `NSTextView` (not `TextEditor`) so the cursor can start at the very top
/// of a reply, above the quote, so pasted images can become inline images,
/// and so Markdown can be inserted at the cursor. It is a text view, so the
/// main window's single-key shortcuts never fire while typing here.
///
/// Inline image references (`![name](cid:…)`) are drawn as tokens: bg/inset
/// behind the reference and text/secondary text, through temporary layout
/// attributes, so the stored text stays plain Markdown. Markdown marker
/// characters (`#`, `**`, backticks, `>`, list bullets, link punctuation) are
/// drawn in text/tertiary the same way (see `MarkdownMarkers`).
///
/// With `stylesMarkdown` on (the compose window and Zen) the text also looks
/// formatted while it is written: bold is semibold, italic is italic, struck
/// text is struck, code and tables are monospaced and heading lines larger
/// (see `MarkdownStyles` and `MarkdownEditorStyling.swift`). Those are fonts,
/// so they are attributes of the text storage, never part of the string: the
/// stored text stays plain Markdown and the markers stay in it. The same
/// switch turns on the formatting shortcuts (`⌘B`, `⌘I`, `⌘K`) and the
/// toolbar's actions (`formatRequest`).
struct MarkdownEditor: NSViewRepresentable {
    /// The current text.
    let text: String
    /// Whether to take the keyboard with the cursor at the start when shown.
    let focusAtStart: Bool
    /// Whether the cursor is at the start when the keyboard comes later (Tab
    /// from a field), before the signature; else it is at the end.
    var startsAtStart: Bool = false
    /// Take the keyboard each time this value changes (the cursor stays
    /// where it is).
    var focusToken: Int = 0
    /// The font (the shared message editor font; SF Pro 18 in Zen).
    var font: NSFont = Typography.messageEditorFont()
    /// The fixed line height (the shared message editor line height; 30 in Zen).
    var lineHeight: CGFloat = Typography.messageEditorLineHeight
    /// Markdown to insert at the cursor (an image, a template, a field), if any.
    var insertion: EditorInsertion?
    /// Called with the id of an insertion after it was made.
    var onInsertionHandled: (@MainActor (UUID) -> Void)?
    /// Whether the text looks formatted while it is written and takes the
    /// formatting shortcuts (the compose window and Zen).
    var stylesMarkdown: Bool = false
    /// A formatting action to apply to the selection (from the toolbar);
    /// applied once per request id. Needs `stylesMarkdown`.
    var formatRequest: MarkdownFormatRequest?
    /// A width to write for an inline image (from the attachment chip's
    /// size menu); applied once per request id, as one undoable edit.
    var imageSizeRequest: InlineImageSizeRequest?
    /// Describes one of the draft's inline images, by content id. When set,
    /// every reference to such an image is shown as a chip with a size
    /// pop-up (see `MarkdownEditorImageSize.swift`).
    var inlineImage: (@MainActor (String) -> InlineImageToken?)?
    /// Turns "Reduce file size" on or off for one of the draft's inline
    /// images, by content id (the line in a chip's size menu).
    var onToggleImageReduction: (@MainActor (String) -> Void)?
    /// Moves when what the image chips show changed without the text
    /// changing (a "Reduce file size" choice, a measured size); the chips
    /// are brought in line on every update of the view.
    var imageChipRevision: Int = 0
    /// Turns a pasted image into the Markdown to insert, or `nil` to refuse it.
    var onPasteImage: (@MainActor (IncomingFile) -> String?)?
    /// Turns pasted HTML that holds a table into the Markdown to insert, or
    /// `nil` when it has none; without it every paste of text is plain.
    var onPasteHTML: (@MainActor (String) -> String?)?
    /// Told when Undo takes the insertion of inline images back (`present`
    /// is `false`: the images leave the draft with their references) and
    /// when Redo repeats it (`true`), with the images' content ids.
    var onInlineImagesUndo: (@MainActor (_ cids: [String], _ present: Bool) -> Void)?
    /// The draft, for the images in text that is copied, cut, dragged or pasted.
    var images: (any EditorImages)?
    /// Handles files dropped on the text: image files to insert inline at the
    /// drop position (the cursor is moved there first), other files to attach.
    /// Returns whether they are taken.
    var onDropFiles: (@MainActor (_ inline: [URL], _ attach: [URL]) -> Bool)?
    /// Told whether a file drag is over the text (the drop highlight shows meanwhile).
    var onFileDragChange: (@MainActor (Bool) -> Void)?
    /// Asked before each edit; `false` leaves the text as it is.
    var acceptsEdits: @MainActor () -> Bool = { true }
    /// The draft's side of Vim mode while that is on; without it the text has none.
    var vim: VimState?
    /// The height of Vim mode's block cursor (24 in Zen).
    var vimCursorHeight: CGFloat = Metrics.scaled(18)
    /// What VoiceOver calls the text.
    var accessibilityName: String = "Message body"
    /// Called with the new text after each edit.
    let onChange: @MainActor (String) -> Void

    /// The active theme, read when the view is built: a theme change makes
    /// SwiftUI update the editor, which recolours its AppKit text.
    var theme: Theme = ActiveTheme.shared.theme

    /// Create the coordinator that relays edits.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The coordinator.
    func makeCoordinator() -> Coordinator {
        let coordinator: Coordinator = Coordinator(onChange: onChange)
        coordinator.focusToken = focusToken
        coordinator.acceptsEdits = acceptsEdits
        coordinator.font = font
        coordinator.lineHeight = lineHeight
        coordinator.stylesMarkdown = stylesMarkdown
        // A request made before this editor existed (Zen was toggled since) is not applied again.
        coordinator.handledFormatID = formatRequest?.id ?? 0
        coordinator.handledImageSizeID = imageSizeRequest?.id ?? 0
        return coordinator
    }

    /// Create the scrolling text view.
    ///
    /// - Parameter context: Carries the coordinator.
    /// - Returns: The scroll view holding the text view.
    func makeNSView(context: Context) -> NSScrollView {
        let textView: MarkdownTextView = MarkdownTextView(frame: .zero)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        let scrollView: NSScrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        Self.style(textView, font: font, lineHeight: lineHeight)
        textView.drawsBackground = false
        // Writing Tools put a view of this colour (white unless set) behind the text and leave it there.
        textView.backgroundColor = .clear
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.string = text
        textView.delegate = context.coordinator
        textView.onPasteImage = onPasteImage
        textView.onPasteHTML = onPasteHTML
        textView.inlineImage = inlineImage
        textView.onToggleImageReduction = onToggleImageReduction
        textView.onInlineImagesUndo = onInlineImagesUndo
        textView.images = images
        textView.onDropFiles = onDropFiles
        textView.onFileDragChange = onFileDragChange
        textView.setAccessibilityLabel(accessibilityName)
        textView.formatsMarkdown = stylesMarkdown
        textView.textStorage?.delegate = context.coordinator
        textView.layoutManager?.delegate = textView.imageTokenLayout
        context.coordinator.restyle(textView, everything: true)
        updateVim(textView, coordinator: context.coordinator)
        if startsAtStart {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        if focusAtStart {
            DispatchQueue.main.async { [weak textView] in
                MainActor.assumeIsolated { textView?.takeKeyboard(atStart: true) }
            }
        }
        return scrollView
    }

    /// Replace the text only when it changed from outside (an account switch,
    /// a removed image), keeping the cursor otherwise and forgetting the
    /// undo steps, which no longer fit the text; recolour it after a
    /// theme change; insert pending Markdown.
    ///
    /// - Parameters:
    ///   - scrollView: The scroll view.
    ///   - context: Carries the coordinator.
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.acceptsEdits = acceptsEdits
        guard let textView = scrollView.documentView as? MarkdownTextView else {
            return
        }
        textView.onPasteImage = onPasteImage
        textView.onPasteHTML = onPasteHTML
        textView.inlineImage = inlineImage
        textView.onToggleImageReduction = onToggleImageReduction
        textView.onInlineImagesUndo = onInlineImagesUndo
        textView.images = images
        textView.onDropFiles = onDropFiles
        textView.onFileDragChange = onFileDragChange
        textView.formatsMarkdown = stylesMarkdown
        let restylesAll: Bool =
            context.coordinator.font != font || context.coordinator.lineHeight != lineHeight
            || context.coordinator.stylesMarkdown != stylesMarkdown || context.coordinator.styledTheme != theme
        context.coordinator.font = font
        context.coordinator.lineHeight = lineHeight
        context.coordinator.stylesMarkdown = stylesMarkdown
        if context.coordinator.markdown(of: textView) != text {
            let replace: () -> Void = {
                let selection: NSRange = textView.selectedRange()
                textView.string = text
                // The undo steps hold ranges of the text that was replaced.
                context.coordinator.undoManager.removeAllActions()
                Self.style(textView, font: font, lineHeight: lineHeight)
                let location: Int = min(selection.location, (text as NSString).length)
                textView.setSelectedRange(NSRange(location: location, length: 0))
                context.coordinator.restyle(textView, everything: true)
            }
            if let controller = textView.vim {
                controller.replacingText(replace)
            } else {
                replace()
            }
        } else if restylesAll {
            Self.style(textView, font: font, lineHeight: lineHeight)
            context.coordinator.restyle(textView, everything: true)
        }
        context.coordinator.styledTheme = theme
        updateVim(textView, coordinator: context.coordinator)
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            // After the current update, when the view tree is settled.
            DispatchQueue.main.async { [weak textView] in
                MainActor.assumeIsolated { textView?.takeKeyboard() }
            }
        }
        if let formatRequest, stylesMarkdown, context.coordinator.handledFormatID != formatRequest.id {
            context.coordinator.handledFormatID = formatRequest.id
            // After the current update: the edit reports the new text to the model.
            DispatchQueue.main.async { [weak textView] in
                MainActor.assumeIsolated {
                    guard let textView else {
                        return
                    }
                    textView.window?.makeFirstResponder(textView)
                    textView.applyFormat(formatRequest.format)
                }
            }
        }
        if let imageSizeRequest, context.coordinator.handledImageSizeID != imageSizeRequest.id {
            context.coordinator.handledImageSizeID = imageSizeRequest.id
            // After the current update: the edit reports the new text to the model.
            DispatchQueue.main.async { [weak textView] in
                MainActor.assumeIsolated {
                    textView?.setImageWidth(imageSizeRequest.width, cid: imageSizeRequest.cid)
                }
            }
        }
        // An image that joined or left the draft gains or loses its pop-up.
        textView.updateImageTokens()
        if let insertion, !context.coordinator.isInserting {
            context.coordinator.isInserting = true
            let handled: (@MainActor (UUID) -> Void)? = onInsertionHandled
            let coordinator: Coordinator = context.coordinator
            DispatchQueue.main.async { [weak textView] in
                MainActor.assumeIsolated {
                    defer { coordinator.isInserting = false }
                    // Without its text view the insertion waits for the next editor.
                    guard let textView else {
                        return
                    }
                    textView.insertMarkdown(insertion.text)
                    handled?(insertion.id)
                }
            }
        }
    }

    /// Apply the font, colour and fixed line height to the whole text and to typing.
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - font: The font.
    ///   - lineHeight: The line height.
    static func style(_ textView: NSTextView, font: NSFont, lineHeight: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = bodyAttributes(font: font, lineHeight: lineHeight)
        let paragraph: NSParagraphStyle = (attributes[.paragraphStyle] as? NSParagraphStyle) ?? NSParagraphStyle.default
        textView.font = font
        textView.textColor = NSColor(Palette.textPrimary)
        textView.insertionPointColor = NSColor(Palette.accent)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attributes
        if let storage = textView.textStorage {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    /// The attributes of body text, also the typing attributes.
    ///
    /// - Parameters:
    ///   - font: The body font.
    ///   - lineHeight: The fixed line height.
    /// - Returns: Font, text/primary and the fixed-line-height paragraph style.
    static func bodyAttributes(font: NSFont, lineHeight: CGFloat) -> [NSAttributedString.Key: Any] {
        let paragraph: NSMutableParagraphStyle = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        return [
            .font: font,
            .foregroundColor: NSColor(Palette.textPrimary),
            .paragraphStyle: paragraph,
        ]
    }

    /// Draw inline image references as tokens, Markdown marker characters
    /// in text/tertiary and template fields in text/accent. Display only: both go through temporary layout
    /// attributes, so the text, undo stack, caret and selection are untouched.
    /// Skipped while an input method has marked text (restyled when it commits).
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - markers: The marker ranges when already scanned, else scanned here.
    ///   - part: The part of the text to recolour (whole paragraphs); the
    ///     whole text unless given. Colours outside it are left as they are.
    static func styleTokens(in textView: NSTextView, markers: [NSRange]? = nil, part: NSRange? = nil) {
        guard let layout = textView.layoutManager, !textView.hasMarkedText() else {
            return
        }
        let whole: NSRange = NSRange(location: 0, length: (textView.string as NSString).length)
        let target: NSRange = part.map { NSIntersectionRange($0, whole) } ?? whole
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: target)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: target)
        // A reference shown as a chip has the chip's own background.
        let chips: Set<NSRange> = Set((textView as? MarkdownTextView)?.imageTokenReferences().map(\.range) ?? [])
        for range in InlineImages.referenceRanges(in: textView.string)
        where NSIntersectionRange(range, target).length > 0 && !chips.contains(range) {
            layout.addTemporaryAttributes(
                [.backgroundColor: NSColor(Palette.inset), .foregroundColor: NSColor(Palette.textSecondary)],
                forCharacterRange: range
            )
        }
        let marker: NSColor = NSColor(Palette.textTertiary)
        for range in markers ?? MarkdownMarkers.ranges(in: textView.string) {
            if range.location >= NSMaxRange(target) {
                break
            }
            if NSMaxRange(range) > target.location {
                layout.addTemporaryAttribute(.foregroundColor, value: marker, forCharacterRange: range)
            }
        }
        // A template's fill-in fields ("{first name}") in text/accent, also
        // while one is still unfilled in a message.
        let field: NSColor = NSColor(Palette.textAccent)
        for range in TemplateFields.ranges(in: textView.string) where NSIntersectionRange(range, target).length > 0 {
            layout.addTemporaryAttribute(.foregroundColor, value: field, forCharacterRange: range)
        }
    }

    /// The text view: pasted and dropped images become inline images, other
    /// dropped files attachments (never their paths as text); Markdown can be inserted.
    final class MarkdownTextView: NSTextView {
        /// Turns a pasted image into Markdown to insert, or refuses it.
        var onPasteImage: (@MainActor (IncomingFile) -> String?)?
        /// Turns pasted HTML that holds a table into Markdown to insert, or
        /// `nil` when it has none.
        var onPasteHTML: (@MainActor (String) -> String?)?
        /// The most UTF-16 units of pasted HTML that are read for tables;
        /// anything larger is pasted as plain text at once.
        static let pastedHTMLLimit: Int = 2_000_000
        /// Told when Undo takes inserted inline images back (`false`) and
        /// when Redo inserts them again (`true`), with their content ids.
        var onInlineImagesUndo: (@MainActor (_ cids: [String], _ present: Bool) -> Void)?
        /// The draft, for the images in copied and pasted text (see `EditorImages.swift`).
        weak var images: (any EditorImages)?
        /// Handles dropped files (image files inline, others attached).
        var onDropFiles: (@MainActor (_ inline: [URL], _ attach: [URL]) -> Bool)?
        /// Told whether a file drag is over the text.
        var onFileDragChange: (@MainActor (Bool) -> Void)?
        /// Whether the formatting shortcuts and actions work here (see
        /// `MarkdownEditorStyling.swift`).
        var formatsMarkdown: Bool = false
        /// Describes one of the draft's inline images; `nil` in an editor
        /// without image chips.
        var inlineImage: (@MainActor (String) -> InlineImageToken?)?
        /// Turns "Reduce file size" on or off for an inline image, by content id.
        var onToggleImageReduction: (@MainActor (String) -> Void)?
        /// The chips inside the text, one per reference to a known image, in text order.
        var imageTokenViews: [ImageTokenView] = []
        /// Hides the references under the chips and makes room for them.
        let imageTokenLayout: ImageTokenLayout = ImageTokenLayout()
        /// The widths of chips already measured, by what they show.
        var imageTokenWidths: [ImageTokenContent: CGFloat] = [:]
        /// Vim mode, while it is on (see `MarkdownEditorVim.swift`).
        var vim: VimController?
        /// What waits until the text is in a window (see `MarkdownEditorFocus.swift`).
        var onceInWindow: (@MainActor (MarkdownTextView) -> Void)?

        /// A new width wraps the text anew: fit the chips to it and put
        /// them where their references went, after the layout that follows.
        ///
        /// - Parameter newSize: The new size.
        override func setFrameSize(_ newSize: NSSize) {
            let widthChanged: Bool = newSize.width != frame.width
            super.setFrameSize(newSize)
            guard widthChanged, !imageTokenViews.isEmpty || vim != nil else {
                return
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.updateImageTokens()
                    self?.vim?.showCursor()
                }
            }
        }

        /// Delete backwards; right after a chip, the whole chip.
        ///
        /// - Parameter sender: The sender.
        override func deleteBackward(_ sender: Any?) {
            let selection: NSRange = selectedRange()
            if selection.length == 0,
                let chip = imageTokenReferences().first(where: { NSMaxRange($0.range) == selection.location })
            {
                setSelectedRange(chip.range)
            }
            super.deleteBackward(sender)
        }

        /// Delete forwards; right before a chip, the whole chip.
        ///
        /// - Parameter sender: The sender.
        override func deleteForward(_ sender: Any?) {
            let selection: NSRange = selectedRange()
            if selection.length == 0,
                let chip = imageTokenReferences().first(where: { $0.range.location == selection.location })
            {
                setSelectedRange(chip.range)
            }
            super.deleteForward(sender)
        }

        /// A formatting shortcut (`⌘B`, `⌘I`, `⌘K`) while this text has the
        /// keyboard formats the selection; every other key goes on as usual.
        ///
        /// - Parameter event: The key press.
        /// - Returns: Whether it was used.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if formatsMarkdown, window?.firstResponder === self,
                let format = MarkdownFormat.forShortcut(
                    characters: [event.characters, event.charactersIgnoringModifiers],
                    modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask))
            {
                applyFormat(format)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }

        /// The text view's own drag types plus file URLs and image data.
        override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            let extra: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
            let own: [NSPasteboard.PasteboardType] = super.acceptableDragTypes
            return own + extra.filter { !own.contains($0) }
        }

        /// Accept a drag: files and image data as a copy, text as the text view would.
        ///
        /// - Parameter sender: The drag.
        /// - Returns: The operation.
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let operation: NSDragOperation = super.draggingEntered(sender)
            onFileDragChange?(ComposeDropPlan.forEditor(Self.contents(of: sender.draggingPasteboard)).highlightsEditor)
            return Self.operation(for: sender.draggingPasteboard, text: operation)
        }

        /// The drag left the text: hide the highlight.
        ///
        /// - Parameter sender: The drag.
        override func draggingExited(_ sender: NSDraggingInfo?) {
            super.draggingExited(sender)
            onFileDragChange?(false)
        }

        /// The drag ended (dropped or cancelled): hide the highlight.
        ///
        /// - Parameter sender: The drag.
        override func draggingEnded(_ sender: NSDraggingInfo) {
            super.draggingEnded(sender)
            onFileDragChange?(false)
        }

        /// Keep accepting while the drag moves (the caret follows it).
        ///
        /// - Parameter sender: The drag.
        /// - Returns: The operation.
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let operation: NSDragOperation = super.draggingUpdated(sender)
            return Self.operation(for: sender.draggingPasteboard, text: operation)
        }

        /// Drop: files and image data go to the compose model at the drop
        /// position (see `ComposeDropPlan`); text drops as before.
        ///
        /// - Parameter sender: The drag.
        /// - Returns: Whether the drop was taken.
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onFileDragChange?(false)
            vim?.beginDrop()
            defer { vim?.endDrop() }
            let board: NSPasteboard = sender.draggingPasteboard
            switch ComposeDropPlan.forEditor(Self.contents(of: board)) {
            case .defaultHandling:
                return super.performDragOperation(sender)
            case .files(let inline, let attach):
                placeCaret(at: sender.draggingLocation)
                return onDropFiles?(inline, attach) ?? false
            case .inlineImageData:
                placeCaret(at: sender.draggingLocation)
                guard let image = Self.image(from: board), let markdown = onPasteImage?(image) else {
                    return false
                }
                insertMarkdown(markdown)
                return true
            }
        }

        /// Move the cursor to where a drag was dropped and end the drag caret.
        ///
        /// - Parameter windowPoint: The drop location in window coordinates.
        private func placeCaret(at windowPoint: NSPoint) {
            let index: Int = characterIndexForInsertion(at: convert(windowPoint, from: nil))
            setSelectedRange(NSRange(location: index, length: 0))
            cleanUpAfterDragOperation()
        }

        /// The drag operation for a pasteboard.
        ///
        /// - Parameters:
        ///   - board: The drag pasteboard.
        ///   - text: What the text view itself answered.
        /// - Returns: Copy for files and image data, else the text view's answer.
        private static func operation(for board: NSPasteboard, text: NSDragOperation) -> NSDragOperation {
            switch ComposeDropPlan.forEditor(contents(of: board)) {
            case .defaultHandling:
                return text
            case .files, .inlineImageData:
                return .copy
            }
        }

        /// What a drag pasteboard carries: its file URLs (typed) and whether it has image data.
        ///
        /// - Parameter board: The drag pasteboard.
        /// - Returns: The contents.
        static func contents(of board: NSPasteboard) -> DragContents {
            let urls: [URL] = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let hasImageData: Bool = board.availableType(from: [.png, .tiff]) != nil
            return DragContents(files: urls.map { DroppedFile(url: $0) }, hasImageData: hasImageData)
        }

        /// Paste: an image without text on the pasteboard becomes an inline
        /// image; HTML that holds a table becomes Markdown with the table
        /// as a pipe table (`pasteTables(from:)`); everything else pastes
        /// as plain text.
        ///
        /// - Parameter sender: The menu item or key equivalent.
        override func paste(_ sender: Any?) {
            let board: NSPasteboard = NSPasteboard.general
            if board.string(forType: .string) == nil, let image = Self.image(from: board), let onPasteImage {
                if let markdown = onPasteImage(image) {
                    insertMarkdown(markdown)
                }
                return
            }
            if pasteTables(from: board) {
                return
            }
            pasteAsPlainText(sender)
        }

        /// Paste a pasteboard's HTML as Markdown when it holds a table.
        ///
        /// The Markdown that `onPasteHTML` gives replaces the selection on a
        /// paragraph of its own (`PastedBlock`), as one step to undo, and
        /// the cursor ends after it.
        ///
        /// - Parameter board: The pasteboard.
        /// - Returns: Whether something was pasted; `false` when the editor
        ///   converts no HTML, the pasteboard has none or more than
        ///   `pastedHTMLLimit`, or the HTML has no table, so the caller
        ///   pastes the plain text.
        func pasteTables(from board: NSPasteboard) -> Bool {
            guard let onPasteHTML, let html = Self.html(from: board), html.utf16.count <= Self.pastedHTMLLimit,
                let markdown = onPasteHTML(html)
            else {
                return false
            }
            let selection: NSRange = selectedRange()
            breakUndoCoalescing()
            insertText(PastedBlock.text(markdown, in: string, selection: selection), replacementRange: selection)
            breakUndoCoalescing()
            return true
        }

        /// The HTML a pasteboard offers.
        ///
        /// - Parameter board: The pasteboard.
        /// - Returns: The HTML as text, or `nil` when it offers none.
        static func html(from board: NSPasteboard) -> String? {
            if let html = board.string(forType: .html) {
                return html
            }
            return board.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) }
        }

        /// Insert Markdown at the cursor, as typing would (undoable).
        /// Markdown that references inline images is an undo step of its
        /// own, apart from the typing before and after it, and that step
        /// also reports the images (`onInlineImagesUndo`), so Undo takes
        /// them out of the draft and Redo puts them back.
        ///
        /// - Parameter markdown: The text.
        func insertMarkdown(_ markdown: String) {
            let cids: [String] = InlineImages.references(in: markdown)
            guard !cids.isEmpty, let undoManager else {
                insertText(markdown, replacementRange: selectedRange())
                return
            }
            breakUndoCoalescing()
            undoManager.beginUndoGrouping()
            insertText(markdown, replacementRange: selectedRange())
            registerInlineImagesUndo(cids: cids, present: false)
            undoManager.endUndoGrouping()
            breakUndoCoalescing()
        }

        /// Register the report of inline images for the next Undo (or, while
        /// undoing, the next Redo) of their insertion; the opposite report
        /// is registered when it runs.
        ///
        /// - Parameters:
        ///   - cids: The images' content ids.
        ///   - present: Whether the images belong in the draft after that step.
        func registerInlineImagesUndo(cids: [String], present: Bool) {
            undoManager?.registerUndo(withTarget: self) { textView in
                MainActor.assumeIsolated {
                    textView.onInlineImagesUndo?(cids, present)
                    textView.registerInlineImagesUndo(cids: cids, present: !present)
                }
            }
        }

        /// A PNG or TIFF image on the pasteboard, as a PNG file without the
        /// place it was taken.
        ///
        /// - Parameter board: The pasteboard.
        /// - Returns: The image, or `nil` when there is none.
        static func image(from board: NSPasteboard) -> IncomingFile? {
            if let png = board.data(forType: .png) {
                return IncomingFile(
                    filename: InlineImages.pastedFilename, mime: "image/png", data: PhotoLocation.removed(from: png))
            }
            if let tiff = board.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
                let png = rep.representation(using: .png, properties: [:])
            {
                return IncomingFile(filename: InlineImages.pastedFilename, mime: "image/png", data: png)
            }
            return nil
        }
    }

    /// Relays text changes to SwiftUI and restyles tokens and, with
    /// `stylesMarkdown`, the formatted text (see `MarkdownEditorStyling.swift`).
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        /// Receives the new text.
        var onChange: @MainActor (String) -> Void
        /// Asked before each edit.
        var acceptsEdits: @MainActor () -> Bool = { true }
        /// Whether a pending insertion is scheduled (so it is inserted once).
        var isInserting: Bool = false
        /// The theme the text was last coloured with.
        var styledTheme: Theme?
        /// The focus token already acted on.
        var focusToken: Int = 0
        /// The body font.
        var font: NSFont = Typography.messageEditorFont()
        /// The fixed line height.
        var lineHeight: CGFloat = Typography.messageEditorLineHeight
        /// Whether the text looks formatted while it is written.
        var stylesMarkdown: Bool = false
        /// The id of the formatting request already applied.
        var handledFormatID: Int = 0
        /// The id of the image size request already applied.
        var handledImageSizeID: Int = 0
        /// The text view's Vim mode, told which characters change.
        weak var vim: VimController?
        /// The characters edited since the last restyle, if any.
        var editedRange: NSRange?
        /// The fence delimiters at the last restyle (`nil` before the first).
        var styledFences: [Int]?
        /// The editor's own undo steps, apart from the window's other
        /// fields, so they can be forgotten when the text is replaced.
        let undoManager: EditorUndoManager = EditorUndoManager()

        /// Create a coordinator.
        ///
        /// - Parameter onChange: Receives the new text.
        init(onChange: @escaping @MainActor (String) -> Void) {
            self.onChange = onChange
        }

        /// The undo manager of the editor's text.
        ///
        /// - Parameter view: The text view.
        /// - Returns: The editor's own undo manager.
        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        /// Refuse an edit the draft would not take.
        ///
        /// - Parameters:
        ///   - textView: The text view.
        ///   - affectedCharRange: What would be replaced.
        ///   - replacementString: The new text.
        /// - Returns: Whether the text may change.
        func textView(
            _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
        ) -> Bool {
            acceptsEdits()
        }

        /// Report an edit.
        ///
        /// - Parameter notification: Carries the text view.
        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            noteTextLists(in: textView)
            restyle(textView, everything: false)
            onChange(markdown(of: textView))
        }
    }
}
