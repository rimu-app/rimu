import AppKit
import SwiftUI

/// Connects the search field's caret to the model through AppKit: reports
/// every selection change of the field editor working for the neighbouring
/// text field (caret and length), lets the model read the caret while it
/// handles an edit, and moves the caret or selects a range (taking the
/// keyboard back first) when the request changes.
/// Put it in the `.background` of the `TextField`, next to `TextFieldFocuser`.
struct SearchCaretBridge: NSViewRepresentable {
    /// The caret to move to; applied whenever its token changes.
    let request: SearchCaretRequest?
    /// Called on the main thread with the caret (the selection's start) and
    /// the selection's length after each selection change.
    let onCaret: @MainActor (Int, Int) -> Void
    /// Receives a reader of the current caret (or `nil` while not editing).
    let installReader: @MainActor (@escaping @MainActor () -> Int?) -> Void

    /// Create the probe.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The probe view.
    func makeNSView(context: Context) -> ProbeView {
        let view: ProbeView = ProbeView()
        view.onCaret = onCaret
        view.appliedToken = request?.token
        installReader { [weak view] in view?.caret }
        return view
    }

    /// Hand the probe the latest callback and apply a new caret request.
    ///
    /// - Parameters:
    ///   - view: The probe.
    ///   - context: Unused.
    func updateNSView(_ view: ProbeView, context: Context) {
        view.onCaret = onCaret
        guard let request, request.token != view.appliedToken else {
            return
        }
        view.appliedToken = request.token
        // After SwiftUI has put the new text into the field.
        DispatchQueue.main.async {
            view.moveCaret(to: request.caret, length: request.length)
        }
    }

    /// The probe: watches the field editor's selection.
    final class ProbeView: NSView {
        /// Called with the caret and the selection's length after each selection change.
        var onCaret: (@MainActor (Int, Int) -> Void)?
        /// The last caret request applied.
        var appliedToken: Int?
        /// The selection observation.
        private var observer: NSObjectProtocol?

        /// The text field this probe serves.
        private var field: NSTextField? {
            TextFieldFocuser.nearestTextField(to: self)
        }

        /// The caret of the field editor (the selection's start), while the field is edited.
        var caret: Int? {
            selection?.location
        }

        /// The selection of the field editor, while the field is edited.
        var selection: NSRange? {
            guard let editor = field?.currentEditor() as? NSTextView else {
                return nil
            }
            return editor.selectedRange()
        }

        /// Start or stop observing as the probe enters or leaves a window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
            guard window != nil else {
                return
            }
            observer = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
            ) { [weak self] notification in
                // Delivered on the main queue.
                nonisolated(unsafe) let sender: AnyObject? = notification.object as AnyObject?
                MainActor.assumeIsolated {
                    guard let self, let editor = self.field?.currentEditor(), editor === sender, let selection = self.selection else {
                        return
                    }
                    self.onCaret?(selection.location, selection.length)
                }
            }
        }

        /// Give the field the keyboard if it lost it (a click on the hint
        /// panel or a filter chip) and put the caret at an offset, or select
        /// a range from it.
        ///
        /// - Parameters:
        ///   - caret: The caret or the selection's start, a UTF-16 offset.
        ///   - length: The selection's length (0: a caret).
        func moveCaret(to caret: Int, length: Int) {
            guard let window, let field else {
                return
            }
            if field.currentEditor() == nil {
                window.makeFirstResponder(field)
            }
            guard let editor = field.currentEditor() else {
                return
            }
            let textLength: Int = (editor.string as NSString).length
            let start: Int = min(caret, textLength)
            editor.selectedRange = NSRange(location: start, length: min(length, textLength - start))
        }
    }
}
