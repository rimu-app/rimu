import AppKit

// Vim mode in the text of a message. The text view hands its keys, edits and
// selections to a `VimController`; without one nothing here does anything.

extension MarkdownEditor {
    /// The editor goes away: its Vim mode stops listening.
    ///
    /// - Parameters:
    ///   - scrollView: The scroll view holding the text view.
    ///   - coordinator: The coordinator.
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.vim?.detach()
    }

    /// Turn Vim mode on or off in the text view, as the editor asks now.
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - coordinator: The coordinator, which is its delegate.
    func updateVim(_ textView: MarkdownTextView, coordinator: Coordinator) {
        if textView.vim?.state !== vim {
            textView.vim?.detach()
            textView.vim = vim.map { VimController(textView: textView, state: $0) }
            coordinator.vim = textView.vim
        }
        textView.vim?.acceptsEdits = acceptsEdits
        textView.vim?.cursorHeight = vimCursorHeight
        textView.vim?.showCursor()
    }
}

extension MarkdownEditor.MarkdownTextView {
    /// A key: Vim's outside Insert, and Esc everywhere.
    ///
    /// - Parameter event: The key press.
    override func keyDown(with event: NSEvent) {
        guard let vim else {
            super.keyDown(with: event)
            return
        }
        switch vim.handle(event) {
        case .used:
            break
        case .native:
            super.keyDown(with: event)
        case .nativeWithoutText:
            vim.withoutText { super.keyDown(with: event) }
        }
    }

    /// Insert text: typed text, also from dictation, the character viewer or
    /// a service, which insert in any mode.
    ///
    /// - Parameters:
    ///   - string: The text.
    ///   - replacementRange: What it replaces.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if vim?.refusesText != true {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    /// Show what an input method composes.
    ///
    /// - Parameters:
    ///   - string: The text so far.
    ///   - selectedRange: The selection in it.
    ///   - replacementRange: What it replaces.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard vim?.refusesText != true else {
            return
        }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        vim?.showCursor()
    }

    /// Ask whether the text may change.
    ///
    /// - Parameters:
    ///   - affectedRanges: What would be replaced.
    ///   - replacementStrings: The new texts.
    /// - Returns: Whether it may.
    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard let vim else {
            return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        }
        guard isEditable, vim.acceptsEdits(), !vim.refusesText else {
            return false
        }
        vim.willChangeText()
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    /// An edit is complete.
    override func didChangeText() {
        super.didChangeText()
        vim?.didChangeText()
    }

    /// The selection changes.
    ///
    /// - Parameters:
    ///   - ranges: The selected ranges.
    ///   - affinity: The side of a wrapped line the cursor is on.
    ///   - stillSelectingFlag: Whether the mouse goes on selecting.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        vim?.selectionChanged(stillSelecting: stillSelectingFlag)
    }

    /// The text gets the keyboard.
    ///
    /// - Returns: Whether it takes it.
    override func becomeFirstResponder() -> Bool {
        let takes: Bool = super.becomeFirstResponder()
        // On the next turn: the window names its first responder after this.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.vim?.showCursor() }
        }
        return takes
    }

    /// The text loses the keyboard.
    ///
    /// - Returns: Whether it lets go.
    override func resignFirstResponder() -> Bool {
        let letsGo: Bool = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.vim?.showCursor() }
        }
        return letsGo
    }
}
