import AppKit

/// Runs Vim's keys on a text view: hands each key to the engine, makes the
/// edit it answers with, and shows the cursor and the selection.
///
/// The engine's cursor and the view's selection are the same thing in two
/// places. A change the view makes by itself (a click, ⌘A, a paste) is taken
/// over by `selectionChanged(stillSelecting:)` and `didChangeText()`; one made
/// here is marked `isActing`, so it is not.
@MainActor
final class VimController {
    /// How the text view goes on with a key.
    enum KeyUse {
        /// It is used up.
        case used
        /// The text view handles it as without Vim mode.
        case native
        /// The text view handles it, but nothing is typed.
        case nativeWithoutText
    }

    /// The text view.
    private weak var textView: MarkdownEditor.MarkdownTextView?
    /// What the views around the text see.
    let state: VimState
    /// The engine.
    private(set) var engine: VimEngine = VimEngine()
    /// Asked before each edit; `false` leaves the text as it is.
    var acceptsEdits: @MainActor () -> Bool = { true }
    /// The height of the block cursor.
    var cursorHeight: CGFloat = Metrics.scaled(18)
    /// The block cursor.
    let cursorView: VimCursorView = VimCursorView()
    /// Whether what the text view types is dropped (a key that only moves there).
    private(set) var refusesText: Bool = false
    /// Whether a change of the text or the selection is this controller's own.
    private var isActing: Bool = false
    /// Whether the text view is between the start and the end of an edit of its own.
    private var isEditing: Bool = false
    /// Whether an undo or redo runs.
    private var isRestoring: Bool = false
    /// Whether the mouse is selecting.
    private var isSelecting: Bool = false
    /// Whether something is being dropped on the text.
    private var isDropping: Bool = false
    /// The selection last seen, and whether it grows at its start.
    private var seen: (selection: NSRange, growsAtStart: Bool) = (NSRange(), false)
    /// Where the first change of the running undo or redo is.
    private var restoredAt: Int?
    /// The selection the text view was given last.
    private var shownSelection: NSRange?
    /// The undo manager's and the window's notifications.
    private var observers: [NSObjectProtocol] = []

    /// Turn Vim mode on in a text view; it starts in Insert.
    ///
    /// - Parameters:
    ///   - textView: The text view, with its delegate set.
    ///   - state: What the views around the text see.
    init(textView: MarkdownEditor.MarkdownTextView, state: VimState) {
        self.textView = textView
        self.state = state
        state.attach(self)
        state.update(from: self)
        textView.addSubview(cursorView)
        cursorView.isHidden = true
        guard let undoManager else {
            return
        }
        // One stay in Insert is one step, so the steps cannot end with each event.
        textView.breakUndoCoalescing()
        undoManager.spansEvents = true
        observe(.NSUndoManagerWillUndoChange, of: undoManager) { $0.willRestore() }
        observe(.NSUndoManagerWillRedoChange, of: undoManager) { $0.willRestore() }
        observe(.NSUndoManagerDidUndoChange, of: undoManager) { $0.didRestore() }
        observe(.NSUndoManagerDidRedoChange, of: undoManager) { $0.didRestore() }
        observe(NSWindow.didBecomeKeyNotification, of: nil) { $0.showCursor() }
        observe(NSWindow.didResignKeyNotification, of: nil) { $0.showCursor() }
    }

    /// Turn Vim mode off again: the text view is as it was without it.
    func detach() {
        closeStep()
        undoManager?.spansEvents = false
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        cursorView.removeFromSuperview()
        textView?.insertionPointColor = NSColor(Palette.accent)
    }

    /// Listen to a notification.
    ///
    /// - Parameters:
    ///   - name: Its name.
    ///   - object: Who posts it; `nil` for anyone.
    ///   - action: What to do.
    private func observe(_ name: Notification.Name, of object: AnyObject?, action: @escaping @MainActor (VimController) -> Void) {
        // It runs on the main thread only.
        nonisolated(unsafe) let action: @MainActor (VimController) -> Void = action
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                // The undo manager and AppKit post on the main thread.
                MainActor.assumeIsolated {
                    if let self {
                        action(self)
                    }
                }
            })
    }

    /// The steps of the text.
    private var undoManager: EditorUndoManager? {
        textView?.undoManager as? EditorUndoManager
    }

    /// Whether the text has the keyboard of its window.
    var hasKeyboard: Bool {
        textView.map { $0.window?.firstResponder === $0 } ?? false
    }

    /// The text as the engine reads it: an image chip is one character.
    ///
    /// - Parameter textView: The text view.
    /// - Returns: The text.
    private func text(of textView: MarkdownEditor.MarkdownTextView) -> VimText {
        VimText(textView.string, atoms: textView.imageTokenReferences().map(\.range))
    }

    // MARK: Keys

    /// Handle a key press.
    ///
    /// - Parameter event: The key press.
    /// - Returns: How the text view goes on with it.
    func handle(_ event: NSEvent) -> KeyUse {
        guard let textView, !textView.hasMarkedText() else {
            return .native
        }
        switch VimKeyPress(event, mode: engine.mode) {
        case .native:
            return .native
        case .nativeWithoutText:
            return .nativeWithoutText
        case .key(let key):
            handle(key, in: textView)
            return .used
        }
    }

    /// Let the text view move by itself, without typing.
    ///
    /// - Parameter action: The text view's own handling.
    func withoutText(_ action: () -> Void) {
        refusesText = true
        action()
        refusesText = false
    }

    /// Hand a key to the engine and carry out what it answers.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - textView: The text view.
    private func handle(_ key: VimKey, in textView: MarkdownEditor.MarkdownTextView) {
        isEditing = false
        let text: VimText = text(of: textView)
        if engine.mode != .insert {
            closeStep()
            if textView.selectedRange() != shownSelection {
                takeSelection(of: textView)
            }
        }
        let before: VimEngine = engine
        let context: VimContext = VimContext(
            text: text, selection: textView.selectedRange(), register: state.register.content,
            view: VimTextLayout(textView: textView, text: text))
        let response: VimResponse = engine.handle(key, in: context)
        if let history = response.history {
            restore(history)
        }
        if let edit = response.edit, !make(edit, in: textView) {
            // The draft takes no edit now: as if the key had not been pressed.
            engine = before
            if before.mode.isVisual {
                engine.dropPending()
            } else {
                engine.rest(at: before.mode == .insert ? textView.selectedRange().location : before.cursor, in: text)
            }
        } else if let content = response.register {
            state.register.keep(
                content, images: state.images?.inlineImages(cids: InlineImages.references(in: content.text)) ?? [],
                copies: response.copiesToClipboard)
        }
        if engine.mode != .insert {
            closeStep()
        }
        engine.settle(in: self.text(of: textView))
        show(in: textView)
        textView.scrollRangeToVisible(NSRange(location: engine.cursor, length: 0))
    }

    /// Make an edit as one the user made. The images in the new text that the
    /// draft does not have come with it, and Undo takes them out again.
    ///
    /// - Parameters:
    ///   - edit: The edit.
    ///   - textView: The text view.
    /// - Returns: Whether the text took it.
    private func make(_ edit: VimEdit, in textView: MarkdownEditor.MarkdownTextView) -> Bool {
        isActing = true
        defer { isActing = false }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else {
            return false
        }
        var brought: [String] = []
        let cids: [String] = InlineImages.references(in: edit.replacement)
        if !cids.isEmpty, let images = state.images {
            guard let added = images.bringInlineImages(cids: cids, copies: state.register.images) else {
                return false
            }
            brought = added
        }
        textView.textStorage?.replaceCharacters(
            in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: textView.typingAttributes))
        textView.didChangeText()
        if !brought.isEmpty {
            textView.registerInlineImagesUndo(cids: brought, present: false)
        }
        textView.breakUndoCoalescing()
        return true
    }

    /// Show the engine's cursor and selection in the text view, and the mode around it.
    ///
    /// - Parameter textView: The text view.
    private func show(in textView: MarkdownEditor.MarkdownTextView) {
        isActing = true
        let selection: NSRange = engine.selection(in: text(of: textView))
        if textView.selectedRange() != selection {
            textView.setSelectedRange(selection)
        }
        isActing = false
        noteShown(in: textView)
    }

    /// Remember what the text view shows now, and show the rest to match.
    ///
    /// - Parameter textView: The text view.
    private func noteShown(in textView: MarkdownEditor.MarkdownTextView) {
        let selection: NSRange = textView.selectedRange()
        shownSelection = selection
        seen = (selection, engine.isCursorAtStart)
        report()
        showCursor()
    }

    /// Give the engine the text view's selection. The cursor is at the end that moved last.
    ///
    /// - Parameter textView: The text view.
    private func takeSelection(of textView: MarkdownEditor.MarkdownTextView) {
        noteSelection(textView.selectedRange())
        engine.select(textView.selectedRange(), cursorAtStart: seen.growsAtStart, in: text(of: textView))
    }

    /// Find out which end of the selection moves.
    ///
    /// - Parameter selection: The selection now.
    private func noteSelection(_ selection: NSRange) {
        guard selection != seen.selection else {
            return
        }
        let keepsEnd: Bool = NSMaxRange(selection) == NSMaxRange(seen.selection)
        seen = (selection, keepsEnd && selection.location != seen.selection.location)
    }

    /// Tell the views around the text, and VoiceOver, what changed.
    private func report() {
        let mode: VimMode = state.mode
        state.update(from: self)
        if state.mode != mode, hasKeyboard {
            Announcer.say(state.mode.spokenTitle)
        }
    }

    // MARK: Undo

    /// Take steps through the undo history.
    ///
    /// - Parameter history: The steps.
    private func restore(_ history: VimHistoryStep) {
        guard acceptsEdits(), let undoManager else {
            return
        }
        switch history {
        case .undo(let count):
            for _ in 0..<count where undoManager.canUndo {
                undoManager.undo()
            }
        case .redo(let count):
            for _ in 0..<count where undoManager.canRedo {
                undoManager.redo()
            }
        }
    }

    /// End the open undo step: later edits are one of their own.
    private func closeStep() {
        textView?.breakUndoCoalescing()
        undoManager?.closeStep()
    }

    /// An undo or redo starts.
    private func willRestore() {
        isRestoring = true
        restoredAt = nil
    }

    /// An undo or redo is done: outside Insert the cursor goes to where the text changed.
    private func didRestore() {
        isRestoring = false
        isEditing = false
        guard let textView else {
            return
        }
        guard engine.mode != .insert else {
            engine.forgetTyping()
            return
        }
        engine.rest(at: restoredAt ?? engine.cursor, in: text(of: textView))
        show(in: textView)
    }

    // MARK: What the text view does by itself

    /// The text view starts an edit.
    func willChangeText() {
        isEditing = !isActing
    }

    /// The characters of the text changed.
    ///
    /// - Parameters:
    ///   - range: The changed range, in the text after the edit.
    ///   - delta: The change in length.
    func charactersChanged(in range: NSRange, delta: Int) {
        if isRestoring {
            restoredAt = min(restoredAt ?? range.location, range.location)
        } else if !isActing {
            engine.noteTyping(
                replacing: NSRange(location: range.location, length: max(range.length - delta, 0)), with: range.length)
        }
    }

    /// The text view finished an edit. One it made outside Insert (a paste,
    /// dictation, a formatting action) is an undo step of its own.
    func didChangeText() {
        guard !isActing, !isRestoring, let textView else {
            return
        }
        isEditing = false
        if engine.mode != .insert {
            if !isDropping {
                closeStep()
            }
            takeSelection(of: textView)
            show(in: textView)
        }
    }

    /// Something is dropped on the text: the text view puts its cursor there and inserts.
    func beginDrop() {
        if engine.mode != .insert {
            closeStep()
        }
        isDropping = true
    }

    /// The drop is done. Text moved within the message is inserted and
    /// deleted in one event, which is one undo step.
    func endDrop() {
        isDropping = false
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let self, self.engine.mode != .insert {
                    self.closeStep()
                }
            }
        }
    }

    /// The text view's selection changed.
    ///
    /// - Parameter stillSelecting: Whether the mouse goes on selecting.
    func selectionChanged(stillSelecting: Bool) {
        guard !isActing, !isEditing, !isRestoring, engine.mode != .insert, let textView else {
            return
        }
        isSelecting = stillSelecting
        if stillSelecting {
            noteSelection(textView.selectedRange())
            showCursor()
            return
        }
        takeSelection(of: textView)
        if isDropping {
            // What is dropped goes in here, also behind the last character of a line.
            noteShown(in: textView)
        } else {
            show(in: textView)
        }
    }

    /// Replace the whole text from outside: the mode stays, and the cursor as far as it can.
    ///
    /// - Parameter action: Replaces the text and sets the selection.
    func replacingText(_ action: () -> Void) {
        closeStep()
        isActing = true
        action()
        isActing = false
        isEditing = false
        engine.forgetTyping()
        guard engine.mode != .insert, let textView else {
            report()
            return
        }
        takeSelection(of: textView)
        show(in: textView)
    }

    // MARK: The cursor

    /// Put the block cursor where the engine's is, outside Insert; the text
    /// view's own is hidden then.
    func showCursor() {
        guard let textView else {
            return
        }
        let isBlock: Bool = engine.mode != .insert
        let color: NSColor = isBlock ? .clear : NSColor(Palette.accent)
        if textView.insertionPointColor != color {
            textView.insertionPointColor = color
        }
        guard isBlock, !isSelecting, !textView.hasMarkedText(), engine.cursor <= textView.string.utf16.count else {
            cursorView.isHidden = true
            return
        }
        let layout: VimTextLayout = VimTextLayout(textView: textView, text: text(of: textView))
        cursorView.show(
            layout.cursor(at: engine.cursor, height: cursorHeight),
            isFilled: hasKeyboard && (textView.window?.isKeyWindow == true || DevSnapshot.fillsVimCursor()))
    }
}
