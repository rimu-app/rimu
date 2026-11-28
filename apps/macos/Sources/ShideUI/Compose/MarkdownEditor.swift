import AppKit
import SwiftUI

/// The Markdown body editor: a plain-text `NSTextView` (JetBrains Mono 12.5
/// on a 20 pt line, as in Figma), with smart quotes and dashes off so
/// Markdown stays as typed.
///
/// An `NSTextView` (not `TextEditor`) so the cursor can start at the very top
/// of a reply, above the quote, so pasted images can become inline images,
/// and so Markdown can be inserted at the cursor. It is a text view, so the
/// main window's single-key shortcuts never fire while typing here.
///
/// Inline image references (`![name](cid:…)`) are drawn as tokens: bg/inset
/// behind the reference and text/secondary text, through temporary layout
/// attributes, so the stored text stays plain Markdown.
struct MarkdownEditor: NSViewRepresentable {
    /// The current text.
    let text: String
    /// Whether to take the keyboard with the cursor at the start when shown.
    let focusAtStart: Bool
    /// The font (JetBrains Mono 12.5 in the source pane, SF Pro 18 in Zen).
    var font: NSFont = Typography.markdownEditorFont()
    /// The fixed line height (20 in the source pane, 30 in Zen).
    var lineHeight: CGFloat = 20
    /// Markdown to insert at the cursor (from the image button), if any.
    var insertion: String?
    /// Called after `insertion` was inserted.
    var onInsertionHandled: (@MainActor () -> Void)?
    /// Turns a pasted image into the Markdown to insert, or `nil` to refuse it.
    var onPasteImage: (@MainActor (IncomingFile) -> String?)?
    /// Called with the new text after each edit.
    let onChange: @MainActor (String) -> Void

    /// Create the coordinator that relays edits.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The coordinator.
    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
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
    /// a removed image), keeping the cursor otherwise; insert pending Markdown.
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
        if textView.string != text {
            let selection: NSRange = textView.selectedRange()
            textView.string = text
            Self.style(textView, font: font, lineHeight: lineHeight)
            let location: Int = min(selection.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: location, length: 0))
            Self.styleTokens(in: textView)
        } else if textView.font != font {
            Self.style(textView, font: font, lineHeight: lineHeight)
            Self.styleTokens(in: textView)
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

    /// Draw inline image references as tokens (display only; the text is unchanged).
    ///
    /// - Parameter textView: The text view.
    static func styleTokens(in textView: NSTextView) {
        guard let layout = textView.layoutManager else {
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
    }

    /// The text view: pasted images become inline images; Markdown can be inserted.
    final class MarkdownTextView: NSTextView {
        /// Turns a pasted image into Markdown to insert, or refuses it.
        var onPasteImage: (@MainActor (IncomingFile) -> String?)?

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
