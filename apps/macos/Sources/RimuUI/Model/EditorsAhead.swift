import Foundation
import Observation

/// An editor a command opened, and where its text is.
enum EditorPlace: Hashable {
    /// A draft in a compose window, by its `ComposeModel.id`.
    case window(UUID)
    /// A draft in the reply box under a conversation of a window, by the
    /// same id. `closings` are the box's until now (`QuickReplyModel.closings`):
    /// closed and opened again it is another one.
    case box(UUID, closings: Int, in: MailWindow)

    /// The draft's `ComposeModel.id`: what is typed for it goes into its text and no other.
    var editor: UUID {
        switch self {
        case .window(let id), .box(let id, _, _):
            return id
        }
    }
}

/// The window a key is pressed in, as far as it can be meant for an editor to come.
enum KeySource: Hashable {
    /// A window that shows mail.
    case mail(MailWindow)
    /// The compose window of a draft (`ComposeModel.id`).
    case compose(UUID)
}

/// A key pressed for an editor that was not there yet, to be typed into it.
struct HeldKey: Equatable, Sendable {
    /// What it types.
    let characters: String
    /// The same without its modifiers.
    let charactersIgnoringModifiers: String
    /// The hardware key code.
    let keyCode: UInt16
    /// The raw value of its modifier flags.
    let modifiers: UInt
    /// Whether it is the repeat of a held key.
    let isARepeat: Bool
}

/// The editors that commands are opening: a compose window or a reply box
/// that has no keyboard yet. The keys from the command on are meant for the
/// one asked for last. They act on nothing in the window they are pressed in,
/// also when another text has the keyboard there; what they type is kept, and
/// typed into the text of that very editor once it has the keyboard, however
/// long the core takes to answer or the system to give it the keyboard. That
/// ends when the user clicks something, chooses something else or presses
/// Esc, when nothing opens, and when the editor is closed; never because time
/// passed, as the next key would act on the mail then.
@MainActor
@Observable
final class EditorsAhead {
    /// One editor.
    private struct Coming {
        /// What `begin` returned.
        let id: UUID
        /// The window its command was given in.
        let window: MailWindow
        /// The compose window that had the keyboard then, if one had.
        let compose: UUID?
        /// The editor, once it was opened.
        var place: EditorPlace?
        /// Whether it is a compose window that has the keyboard, which its text may not have yet.
        var isInFront: Bool = false
        /// Whether something else opens than was asked for, which gets none of the keys.
        var isAnother: Bool = false
        /// The keys kept for it.
        var typed: [HeldKey] = []
    }

    /// The editors, the one asked for last at the end.
    private var coming: [Coming] = []
    /// Whether an editor that was opened is still there, on screen; every one is while unset.
    @ObservationIgnored var isThere: (@MainActor (EditorPlace) -> Bool)?

    /// The editor the current task opens: what it opens is that one.
    @TaskLocal static var asked: UUID?

    /// Note that a command opens an editor, or go on with the one the
    /// current task was started for.
    ///
    /// - Parameters:
    ///   - window: The window the command was given in.
    ///   - compose: The compose window with the keyboard, if one has it.
    /// - Returns: What `finish` takes, for `asked` while the command runs.
    func begin(in window: MailWindow, compose: UUID? = nil) -> UUID {
        if let asked = Self.asked {
            return asked
        }
        let editor: Coming = Coming(id: UUID(), window: window, compose: compose)
        coming.append(editor)
        return editor.id
    }

    /// The editor the current task was to open is there, without the
    /// keyboard yet. Nothing changes when the user has turned to something
    /// else since, or when no command asked for it.
    ///
    /// - Parameter place: The editor.
    func opens(_ place: EditorPlace) {
        guard let index = coming.firstIndex(where: { $0.id == Self.asked }) else {
            return
        }
        coming[index].place = place
    }

    /// A draft moves from its box into a window of its own: what waits for it goes along.
    ///
    /// - Parameter editor: Its `ComposeModel.id`, while the box is still there.
    func moves(_ editor: UUID) {
        for index in coming.indices where coming[index].place?.editor == editor && isStillThere(coming[index]) {
            coming[index].place = .window(editor)
        }
    }

    /// What opens is not what the current task was asked for, a draft to
    /// somebody else say: the keys act on nothing until it is there, and are not typed into it.
    func opensAnother() {
        for index in coming.indices where coming[index].id == Self.asked {
            coming[index].isAnother = true
            coming[index].typed = []
        }
    }

    /// Whether the keys are still for the editor that the current task was to
    /// open: not once the user has turned to something else, nor when it opens by itself.
    var isAwaited: Bool {
        coming.contains { $0.id == Self.asked }
    }

    /// The window that the command of the current task was given in, while
    /// nothing was asked for after it (`isAwaited`).
    var awaitedWindow: MailWindow? {
        coming.last.flatMap { $0.id == Self.asked ? $0.window : nil }
    }

    /// The command is over: when it opened nothing the keys are the window's again.
    ///
    /// - Parameter id: What `begin` returned.
    func finish(_ id: UUID) {
        remove { $0.id == id && $0.place == nil }
    }

    /// The user chose something else, or gave up waiting: what was typed is dropped.
    func giveUp() {
        remove { _ in true }
    }

    /// An editor is closed: nothing waits for it.
    ///
    /// - Parameter editor: Its `ComposeModel.id`.
    func forget(_ editor: UUID) {
        remove { $0.place?.editor == editor }
    }

    /// A window is closed: what was asked for in it, and the box that was opened there, are not waited for.
    ///
    /// - Parameter window: The window.
    func leave(_ window: MailWindow) {
        remove { coming in
            switch coming.place {
            case .window:
                return false
            case .box(_, _, let its):
                return its == window
            case nil:
                return coming.window == window
            }
        }
    }

    /// Whether the next key in a window is meant for an editor to come. A
    /// compose window takes the keys of every window until it is in front, a
    /// box those of its own and of the one its command was given in.
    ///
    /// - Parameter source: The window.
    /// - Returns: `true` while a key there must act on nothing.
    func areExpected(from source: KeySource) -> Bool {
        next(from: source) != nil
    }

    /// The editor the next key in a window is meant for, when its text is in
    /// that window: a text with the keyboard there takes the key only when it is that one.
    ///
    /// - Parameter source: The window.
    /// - Returns: The editor; `nil` also while it is not there yet, or is in another window.
    func expected(from source: KeySource) -> EditorPlace? {
        next(from: source).flatMap { coming[$0].place }.flatMap { Self.isIn($0, source) ? $0 : nil }
    }

    /// Keep a key for the editor asked for last.
    ///
    /// - Parameters:
    ///   - key: The key. The repeats of the key that gave the command type nothing.
    ///   - source: The window it was pressed in.
    func hold(_ key: HeldKey, from source: KeySource) {
        guard let index = next(from: source), !coming[index].isAnother,
            !key.isARepeat || coming[index].typed.last?.keyCode == key.keyCode
        else {
            return
        }
        coming[index].typed.append(key)
    }

    /// A compose window has the keyboard: the keys of the other windows are
    /// theirs again, its own wait until its text has it.
    ///
    /// - Parameter id: The draft's `ComposeModel.id`.
    func windowTookKeyboard(_ id: UUID) {
        for index in coming.indices where coming[index].place == .window(id) && !coming[index].isInFront {
            coming[index].isInFront = true
        }
    }

    /// Hand over the next key kept for an editor whose text has the
    /// keyboard now. After the last one nothing waits for it any more. What
    /// was typed for a box that was closed since is dropped: opened again it is another one.
    ///
    /// - Parameters:
    ///   - editor: Its `ComposeModel.id`.
    ///   - source: The window its text is in.
    /// - Returns: The key; `nil` when none is left, or its window is not in front yet.
    func takeNext(for editor: UUID, in source: KeySource) -> HeldKey? {
        remove { $0.place?.editor == editor && !isStillThere($0) }
        if let index = coming.firstIndex(where: { Self.isReady($0, editor, in: source) && !$0.typed.isEmpty }) {
            return coming[index].typed.removeFirst()
        }
        remove { Self.isReady($0, editor, in: source) }
        return nil
    }

    /// Whether keys are left for an editor.
    ///
    /// - Parameter editor: Its `ComposeModel.id`.
    /// - Returns: `false` when all were handed over.
    func hasTyped(for editor: UUID) -> Bool {
        coming.contains { $0.place?.editor == editor && !$0.typed.isEmpty }
    }

    /// Whether a coming editor is this one, in this window, which can have its keys.
    ///
    /// - Parameters:
    ///   - coming: The coming editor.
    ///   - editor: The `ComposeModel.id` of the one with the keyboard.
    ///   - source: The window that one's text is in.
    /// - Returns: `true` when what was typed for it can be handed over.
    private static func isReady(_ coming: Coming, _ editor: UUID, in source: KeySource) -> Bool {
        guard let place = coming.place, place.editor == editor, isIn(place, source) else {
            return false
        }
        switch place {
        case .window:
            return coming.isInFront
        case .box:
            return true
        }
    }

    /// Whether an editor's text is in a window.
    ///
    /// - Parameters:
    ///   - place: The editor.
    ///   - source: The window.
    /// - Returns: `false` for a draft on its way from the box in this window to one of its own.
    private static func isIn(_ place: EditorPlace, _ source: KeySource) -> Bool {
        switch (place, source) {
        case (.window(let id), .compose(let its)):
            return id == its
        case (.box(_, _, let window), .mail(let its)):
            return window == its
        case (.window, .mail), (.box, .compose):
            return false
        }
    }

    /// Whether an editor was not closed since it opened; one that is still to open was not.
    ///
    /// - Parameter coming: The editor.
    /// - Returns: `false` once keys can no longer be meant for it.
    private func isStillThere(_ coming: Coming) -> Bool {
        coming.place.map { isThere?($0) ?? true } ?? true
    }

    /// The editor asked for last of those that have the next key of a window.
    ///
    /// - Parameter source: The window.
    /// - Returns: Its index in `coming`.
    private func next(from source: KeySource) -> Int? {
        coming.lastIndex { coming in
            guard isStillThere(coming) else {
                return false
            }
            switch (coming.place, source) {
            case (.window(let id), .compose(let pressed)):
                return !coming.isInFront || id == pressed
            case (.window, .mail):
                return !coming.isInFront
            case (.box(_, _, let its), .mail(let pressed)):
                return its == pressed || coming.window == pressed
            case (nil, .mail(let pressed)):
                return coming.window == pressed
            case (.box, .compose(let pressed)), (nil, .compose(let pressed)):
                return coming.compose == pressed
            }
        }
    }

    /// Remove editors, and what was typed for them.
    ///
    /// - Parameter isIt: Tells which.
    private func remove(_ isIt: (Coming) -> Bool) {
        if coming.contains(where: isIt) {
            coming.removeAll(where: isIt)
        }
    }
}

extension AppModel {
    /// The editors a command is opening.
    var editors: EditorsAhead {
        compose.editors
    }

    /// Note that a command given now opens an editor (`EditorsAhead.begin`).
    ///
    /// - Parameter window: The window it is given in.
    /// - Returns: What `EditorsAhead.finish` takes.
    func beginEditor(in window: MailWindow) -> UUID {
        editors.begin(in: window, compose: compose.keyboardID)
    }

    /// Whether a command opens an editor when it can run.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when the keys after it are typed. Of Undo its action tells (`UndoOffer.opensText`).
    static func opensEditor(_ command: MailCommand) -> Bool {
        switch command {
        case .compose, .reply, .replyAll, .forward:
            return true
        case .next, .previous, .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead,
            .focusSearch, .clearSearch, .undo, .nextInThread, .previousInThread, .lastInThread, .firstInThread,
            .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .saveSearch, .saveMessage, .saveAllAttachments, .showHeaders, .showRawMessage, .filterUnread,
            .filterStarred, .filterAttachments, .findInMessage, .findNextMatch, .findPreviousMatch,
            .openCommandPalette, .sync, .addAccount, .showActivity:
            return false
        }
    }

    /// Start what opens an editor: from now until that has the keyboard, or
    /// nothing opens, the keys of the window with the keyboard are kept for it.
    ///
    /// - Parameter start: Starts it. A task made in it is known to open the editor.
    /// - Returns: The task.
    func startOpeningEditor(_ start: () -> Task<Void, Never>) -> Task<Void, Never> {
        let editor: UUID = beginEditor(in: windowInFront)
        let task: Task<Void, Never> = EditorsAhead.$asked.withValue(editor) { start() }
        return Task {
            await task.value
            editors.finish(editor)
        }
    }

    /// The current task is not going to open the editor it was started for
    /// after all, whatever else it still does: the keys are the window's again.
    func editorStaysAway() {
        if let editor = EditorsAhead.asked {
            editors.finish(editor)
        }
    }

    /// Do what opens an editor, as `startOpeningEditor` starts it.
    ///
    /// - Parameter work: What to do.
    /// - Returns: What it returned.
    func openingEditor<Result>(_ work: @MainActor () async -> Result) async -> Result {
        guard EditorsAhead.asked == nil else {
            return await work()
        }
        let editor: UUID = beginEditor(in: windowInFront)
        let result: Result = await EditorsAhead.$asked.withValue(editor) { await work() }
        editors.finish(editor)
        return result
    }

    /// Open an editor's window within the click or key that asks for it.
    ///
    /// - Parameter open: Opens it.
    func openNow(_ open: () -> Void) {
        let editor: UUID = beginEditor(in: windowInFront)
        EditorsAhead.$asked.withValue(editor) { open() }
        editors.finish(editor)
    }

    /// Open a reply box, which is to have the keyboard.
    ///
    /// - Parameter quick: The box.
    func showBox(_ quick: QuickReplyModel) {
        quick.open()
        if quick.takesRecipientFirst {
            quick.openAddressInput(.to)
        }
        expectKeyboard(of: quick)
    }

    /// Open the reply box of a draft that Undo brought back. Its tab or window
    /// comes in front, so that what is typed after Undo is seen where it
    /// goes, unless the user turned to something else since: then it waits
    /// where it is, and nothing is typed into it.
    ///
    /// - Parameter quick: The box.
    func showRestoredBox(_ quick: QuickReplyModel) {
        if let shown = reader(holding: quick), let asked = editors.awaitedWindow, asked == windowInFront, !compose.hasKeyboard {
            bringForward(shown, from: asked)
        }
        showBox(quick)
    }

    /// Bring a conversation's tab or window in front.
    ///
    /// - Parameters:
    ///   - shown: The conversation's reader.
    ///   - window: The window in front.
    private func bringForward(_ shown: ReaderModel, from window: MailWindow) {
        if let id = shown.messageWindow {
            if window != .message(id) {
                messageWindows.requestWindow(id)
            }
            return
        }
        tabs.bringForward(tabs.tabs.first { $0.reader === shown })
        if window.isMessageWindow {
            environment.showMainWindow()
        }
    }

    /// Note that a reply box opened, and is about to have the keyboard. A
    /// selection in the list, which hides the reading pane, ends for it. One
    /// that is not on screen, in a tab behind another say, does not get it: nothing is typed for it.
    ///
    /// - Parameter quick: The box.
    func expectKeyboard(of quick: QuickReplyModel) {
        guard let shown = reader(holding: quick), editors.isAwaited else {
            return
        }
        if shown === reader, showsBulkView {
            clearSelection()
            // As with Esc, the cursor is on what the pane shows again.
            if let row = shown.state.row.flatMap(listRow(showing:)) {
                list.select(row.id)
            }
        }
        if isOnScreen(shown) {
            editors.opens(.box(quick.compose.id, closings: quick.closings, in: window(of: shown)))
        }
    }

    /// Whether an editor that was opened is still there, with a text that can have the keyboard.
    ///
    /// - Parameter place: The editor.
    /// - Returns: `false` once a box was closed, moved into a window, or left with its conversation or tab.
    func isThere(_ place: EditorPlace) -> Bool {
        switch place {
        case .window(let id):
            return compose.model(for: id) != nil
        case .box(let id, let closings, let window):
            guard let quick = quickReply(composeID: id), quick.isOpen, quick.closings == closings,
                let shown = reader(holding: quick)
            else {
                return false
            }
            return self.window(of: shown) == window && isOnScreen(shown)
        }
    }

    /// Whether a conversation is what its window shows.
    ///
    /// - Parameter shown: Its reader.
    /// - Returns: `false` for a tab behind another, and for the reading pane
    ///   while that has the Outbox's message or a selection.
    private func isOnScreen(_ shown: ReaderModel) -> Bool {
        if shown.messageWindow != nil {
            return true
        }
        guard let tab = tabs.active else {
            return shown === reader && list.source != .outbox && !showsBulkView
        }
        return tab.reader === shown
    }

    /// Whether a key pressed in a window is typed into the editor to come:
    /// one does, and no question, menu or picker is in front there.
    ///
    /// - Parameter window: The window.
    /// - Returns: `true` when the key is to be kept (`EditorsAhead.hold`).
    func keepsKeys(of window: MailWindow) -> Bool {
        editors.areExpected(from: .mail(window)) && hasKeysOfItsOwn(window)
    }

    /// Whether nothing over a window has its keys.
    ///
    /// - Parameter window: The window.
    /// - Returns: `false` while a question, a menu or a picker is in front, or a question is about to be.
    func hasKeysOfItsOwn(_ window: MailWindow) -> Bool {
        question(in: window) == nil && !questions.areExpected(in: window) && (window.isMessageWindow || !isCovered)
    }

    /// What tells when keys kept for a box may be typed into it, besides the keyboard going there.
    ///
    /// - Parameter window: The box's window.
    /// - Returns: Values that change then.
    func heldKeysState(of window: MailWindow) -> HeldKeysState {
        HeldKeysState(
            editor: editors.expected(from: .mail(window)), isFree: hasKeysOfItsOwn(window), isInFront: windowInFront == window)
    }
}

/// See `AppModel.heldKeysState(of:)`.
struct HeldKeysState: Equatable {
    /// The editor in the window that the keys are for.
    let editor: EditorPlace?
    /// Whether nothing over the window has them.
    let isFree: Bool
    /// Whether no other window that shows mail is in front.
    let isInFront: Bool
}
