import AppKit
import SwiftUI

/// Reports whether the text field it is attached to has the keyboard, as
/// AppKit sees it (the window's first responder), not as `@FocusState` does.
///
/// `@FocusState` misses focus given through AppKit (`TextFieldFocuser`) and
/// focus taken away by `makeFirstResponder(nil)`, so the field's focused
/// look follows the window's first responder instead. Put it in the
/// `.background` of a `TextField`, next to `TextFieldFocuser`.
struct TextFieldFocusObserver: NSViewRepresentable {
    /// Called on the main thread whenever the field gains or loses the keyboard.
    let onChange: @MainActor (Bool) -> Void

    /// Create the invisible probe that watches its window.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The probe view.
    func makeNSView(context: Context) -> ProbeView {
        let view: ProbeView = ProbeView()
        view.onChange = onChange
        return view
    }

    /// Hand the probe the latest callback.
    ///
    /// - Parameters:
    ///   - view: The probe.
    ///   - context: Unused.
    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
    }

    /// Whether a text field is being edited given the window's first responder.
    ///
    /// - Parameters:
    ///   - field: The field, or `nil` when none was found.
    ///   - firstResponder: The window's first responder.
    /// - Returns: `true` when the responder is the field itself or the field
    ///   editor working for it.
    static func isEditing(_ field: NSTextField?, firstResponder: NSResponder?) -> Bool {
        guard let field, let firstResponder else {
            return false
        }
        if firstResponder === field {
            return true
        }
        guard let editor: NSText = field.currentEditor() else {
            return false
        }
        return editor === firstResponder
    }

    /// The probe: observes its window's first responder with key-value observing.
    final class ProbeView: NSView {
        /// Called with the new focus state when it changes.
        var onChange: (@MainActor (Bool) -> Void)?
        /// The first-responder observation of the current window.
        private var observation: NSKeyValueObservation?
        /// The last state reported, so unchanged states are not reported again.
        private var lastReported: Bool?

        /// Watch the new window's first responder (or stop when removed).
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] _, _ in
                // Key-value notifications for the first responder arrive on the main thread.
                MainActor.assumeIsolated { self?.report() }
            }
        }

        /// Report the field's focus state if it changed. Deferred to the next
        /// run loop turn so SwiftUI state is never changed during a view update.
        private func report() {
            let editing: Bool = TextFieldFocusObserver.isEditing(
                TextFieldFocuser.nearestTextField(to: self), firstResponder: window?.firstResponder)
            guard editing != lastReported else {
                return
            }
            lastReported = editing
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(editing)
            }
        }
    }
}
