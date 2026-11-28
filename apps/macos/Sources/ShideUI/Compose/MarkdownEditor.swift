import AppKit
import SwiftUI

/// The Markdown body editor: a plain-text `NSTextView` in a monospaced font,
/// with smart quotes and dashes off so Markdown stays as typed.
///
/// An `NSTextView` (not `TextEditor`) so the cursor can start at the very top
/// of a reply, above the quote. It is a text view, so the main window's
/// single-key shortcuts never fire while typing here.
struct MarkdownEditor: NSViewRepresentable {
    /// The current text.
    let text: String
    /// Whether to take the keyboard with the cursor at the start when shown.
    let focusAtStart: Bool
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
        textView.font = Typography.markdownEditorFont()
        textView.textColor = NSColor(Palette.textPrimary)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainerInset = NSSize(width: 12, height: 12)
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
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else {
            return
        }
        textView.string = text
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
