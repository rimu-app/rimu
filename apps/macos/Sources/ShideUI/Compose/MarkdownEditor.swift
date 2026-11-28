import AppKit
import SwiftUI

/// The Markdown body editor: a plain-text `NSTextView` (JetBrains Mono 12.5
/// on a 20 pt line, as in Figma), with smart quotes and dashes off so
/// Markdown stays as typed.
///
/// An `NSTextView` (not `TextEditor`) so the cursor can start at the very top
/// of a reply, above the quote. It is a text view, so the main window's
/// single-key shortcuts never fire while typing here.
struct MarkdownEditor: NSViewRepresentable {
    /// The current text.
    let text: String
    /// Whether to take the keyboard with the cursor at the start when shown.
    let focusAtStart: Bool
    /// The font (JetBrains Mono 12.5 in the source pane, SF Pro 18 in Zen).
    var font: NSFont = Typography.markdownEditorFont()
    /// The fixed line height (20 in the source pane, 30 in Zen).
    var lineHeight: CGFloat = 20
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
        let scrollView: NSScrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }
        Self.style(textView, font: font, lineHeight: lineHeight)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.string = text
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel("Message body")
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

    /// Replace the text only when it changed from outside (an account switch
    /// swapping the signature), keeping the cursor otherwise.
    ///
    /// - Parameters:
    ///   - scrollView: The scroll view.
    ///   - context: Carries the coordinator.
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onChange = onChange
        guard let textView = scrollView.documentView as? NSTextView else {
            return
        }
        if textView.string != text {
            textView.string = text
            Self.style(textView, font: font, lineHeight: lineHeight)
        } else if textView.font != font {
            Self.style(textView, font: font, lineHeight: lineHeight)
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

    /// Relays text changes to SwiftUI.
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        /// Receives the new text.
        var onChange: @MainActor (String) -> Void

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
            onChange(textView.string)
        }
    }
}
