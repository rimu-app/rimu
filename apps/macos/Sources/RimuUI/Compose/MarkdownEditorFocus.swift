import AppKit

/// Giving the text the keyboard.
extension MarkdownEditor.MarkdownTextView {
    /// Take the keyboard: now, or on the turn after the text got into a
    /// window. SwiftUI may make the text of a new window well before that.
    ///
    /// - Parameter atStart: Whether the cursor goes before the text, in sight.
    func takeKeyboard(atStart: Bool = false) {
        guard let window else {
            onceInWindow = { $0.takeKeyboard(atStart: atStart) }
            return
        }
        onceInWindow = nil
        window.makeFirstResponder(self)
        if atStart {
            setSelectedRange(NSRange(location: 0, length: 0))
            scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }

    /// Do what waits for a window (`onceInWindow`), when the view tree is settled.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, onceInWindow != nil else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let waiting = self.onceInWindow else {
                    return
                }
                waiting(self)
            }
        }
    }
}
