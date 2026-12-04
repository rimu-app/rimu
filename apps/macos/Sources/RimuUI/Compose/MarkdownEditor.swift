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
struct MarkdownEditor: NSViewRepresentable {
    /// The current text.
    let text: String
    /// Whether to take the keyboard with the cursor at the start when shown.
    let focusAtStart: Bool
    /// Take the keyboard each time this value changes (the cursor stays
    /// where it is).
    var focusToken: Int = 0
    /// The font (the shared message editor font; SF Pro 18 in Zen).
    var font: NSFont = Typography.messageEditorFont()
    /// The fixed line height (the shared message editor line height; 30 in Zen).
    var lineHeight: CGFloat = Typography.messageEditorLineHeight
    /// Markdown to insert at the cursor (from the image button), if any.
    var insertion: String?
    /// Called after `insertion` was inserted.
    var onInsertionHandled: (@MainActor () -> Void)?
    /// Turns a pasted image into the Markdown to insert, or `nil` to refuse it.
    var onPasteImage: (@MainActor (IncomingFile) -> String?)?
    /// Handles files dropped on the text: image files to insert inline at the
    /// drop position (the cursor is moved there first), other files to attach.
    var onDropFiles: (@MainActor (_ inline: [URL], _ attach: [URL]) -> Void)?
    /// Told whether a file drag is over the text (the drop highlight shows meanwhile).
    var onFileDragChange: (@MainActor (Bool) -> Void)?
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
        textView.onDropFiles = onDropFiles
        textView.onFileDragChange = onFileDragChange
        textView.setAccessibilityLabel("Message body")
        Self.styleTokens(in: textView)
        if focusAtStart {
            DispatchQueue.main.async { [weak textView] in
                guard let textView else {
                    return
                }
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
            }
        }
        return scrollView
    }

    /// Replace the text only when it changed from outside (an account switch,
    /// a removed image), keeping the cursor otherwise; recolour it after a
    /// theme change; insert pending Markdown.
    ///
    /// - Parameters:
    ///   - scrollView: The scroll view.
    ///   - context: Carries the coordinator.
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onChange = onChange
        guard let textView = scrollView.documentView as? MarkdownTextView else {
            return
        }
        textView.onPasteImage = onPasteImage
        textView.onDropFiles = onDropFiles
        textView.onFileDragChange = onFileDragChange
        if textView.string != text {
            let selection: NSRange = textView.selectedRange()
            textView.string = text
            Self.style(textView, font: font, lineHeight: lineHeight)
            let location: Int = min(selection.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: location, length: 0))
            Self.styleTokens(in: textView)
        } else if textView.font != font || context.coordinator.styledTheme != theme {
            Self.style(textView, font: font, lineHeight: lineHeight)
            Self.styleTokens(in: textView)
        }
        context.coordinator.styledTheme = theme
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            // After the current update, when the view tree is settled.
            DispatchQueue.main.async { [weak textView] in
                guard let textView else {
                    return
                }
                textView.window?.makeFirstResponder(textView)
            }
        }
        if let insertion, !context.coordinator.isInserting {
            context.coordinator.isInserting = true
            let handled: (@MainActor () -> Void)? = onInsertionHandled
            let coordinator: Coordinator = context.coordinator
            DispatchQueue.main.async { [weak textView] in
                MainActor.assumeIsolated {
                    textView?.insertMarkdown(insertion)
                    handled?()
                    coordinator.isInserting = false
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
        let paragraph: NSMutableParagraphStyle = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(Palette.textPrimary),
            .paragraphStyle: paragraph,
        ]
        textView.font = font
        textView.textColor = NSColor(Palette.textPrimary)
        textView.insertionPointColor = NSColor(Palette.accent)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attributes
        if let storage = textView.textStorage {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    /// Draw inline image references as tokens and Markdown marker characters
    /// in text/tertiary. Display only: both go through temporary layout
    /// attributes, so the text, undo stack, caret and selection are untouched.
    /// Skipped while an input method has marked text (restyled when it commits).
    ///
    /// - Parameter textView: The text view.
    static func styleTokens(in textView: NSTextView) {
        guard let layout = textView.layoutManager, !textView.hasMarkedText() else {
            return
        }
        let whole: NSRange = NSRange(location: 0, length: (textView.string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        for range in InlineImages.referenceRanges(in: textView.string) {
            layout.addTemporaryAttributes(
                [.backgroundColor: NSColor(Palette.inset), .foregroundColor: NSColor(Palette.textSecondary)],
                forCharacterRange: range
            )
        }
        let marker: NSColor = NSColor(Palette.textTertiary)
        for range in MarkdownMarkers.ranges(in: textView.string) {
            layout.addTemporaryAttribute(.foregroundColor, value: marker, forCharacterRange: range)
        }
    }

    /// The text view: pasted and dropped images become inline images, other
    /// dropped files attachments (never their paths as text); Markdown can be inserted.
    final class MarkdownTextView: NSTextView {
        /// Turns a pasted image into Markdown to insert, or refuses it.
        var onPasteImage: (@MainActor (IncomingFile) -> String?)?
        /// Handles dropped files (image files inline, others attached).
        var onDropFiles: (@MainActor (_ inline: [URL], _ attach: [URL]) -> Void)?
        /// Told whether a file drag is over the text.
        var onFileDragChange: (@MainActor (Bool) -> Void)?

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
            let board: NSPasteboard = sender.draggingPasteboard
            switch ComposeDropPlan.forEditor(Self.contents(of: board)) {
            case .defaultHandling:
                return super.performDragOperation(sender)
            case .files(let inline, let attach):
                placeCaret(at: sender.draggingLocation)
                onDropFiles?(inline, attach)
                return onDropFiles != nil
            case .inlineImageData:
                placeCaret(at: sender.draggingLocation)
                guard let image = Self.image(from: board), let onPasteImage else {
                    return false
                }
                if let markdown = onPasteImage(image) {
                    insertMarkdown(markdown)
                }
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
        /// image; everything else pastes as plain text.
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
            pasteAsPlainText(sender)
        }

        /// Insert Markdown at the cursor, as typing would (undoable).
        ///
        /// - Parameter markdown: The text.
        func insertMarkdown(_ markdown: String) {
            insertText(markdown, replacementRange: selectedRange())
        }

        /// A PNG or TIFF image on the pasteboard, as a PNG file.
        ///
        /// - Parameter board: The pasteboard.
        /// - Returns: The image, or `nil` when there is none.
        static func image(from board: NSPasteboard) -> IncomingFile? {
            if let png = board.data(forType: .png) {
                return IncomingFile(filename: "Pasted image.png", mime: "image/png", data: png)
            }
            if let tiff = board.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
                let png = rep.representation(using: .png, properties: [:])
            {
                return IncomingFile(filename: "Pasted image.png", mime: "image/png", data: png)
            }
            return nil
        }
    }

    /// Relays text changes to SwiftUI and restyles tokens.
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        /// Receives the new text.
        var onChange: @MainActor (String) -> Void
        /// Whether a pending insertion is scheduled (so it is inserted once).
        var isInserting: Bool = false
        /// The theme the text was last coloured with.
        var styledTheme: Theme?
        /// The focus token already acted on.
        var focusToken: Int = 0

        /// Create a coordinator.
        ///
        /// - Parameter onChange: Receives the new text.
        init(onChange: @escaping @MainActor (String) -> Void) {
            self.onChange = onChange
        }

        /// Report an edit.
        ///
        /// - Parameter notification: Carries the text view.
        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            MarkdownEditor.styleTokens(in: textView)
            onChange(textView.string)
        }
    }
}
