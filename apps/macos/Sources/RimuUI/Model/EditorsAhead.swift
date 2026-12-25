import Foundation
import Observation

/// Where a text is written.
enum EditorPlace: Hashable {
    /// A compose window.
    case window(UUID)
    /// The reply box under a conversation, in a message window or, with `nil`, in the main window.
    case box(inMessageWindow: UUID?)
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

/// The editors that a command is opening: a compose window or a reply box
/// that has no keyboard yet. The keys from the command on are meant for
/// them. They act on nothing in the window behind; what they type is kept and
/// typed into the editor once it has the keyboard. That ends when the user
/// clicks something, when it turns out that nothing opens, and after
/// `limit`, should the system not give the editor the keyboard.
@MainActor
@Observable
final class EditorsAhead {
    /// One editor.
    private struct Coming {
        /// What `begin` returned.
        let id: UUID
        /// The window its command was given in; `nil` for the main window.
        let window: UUID?
        /// Where it is, once it was opened.
        var place: EditorPlace?
        /// Whether `limit` has passed: the keys are the window's again.
        var isOverdue: Bool = false
        /// Tells one count of `limit` from the next.
        var count: Int = 0
        /// The keys kept for it.
        var typed: [HeldKey] = []
    }

    /// The editors, the one asked for last at the end.
    private var coming: [Coming] = []
    /// What was typed for compose windows that have the keyboard now, until their text has it.
    @ObservationIgnored private var typed: [UUID: [HeldKey]] = [:]
    /// How long the keys wait for an editor, from its command and again from its opening.
    @ObservationIgnored var limit: Duration = .seconds(2)

    /// The editor the current task opens: what it opens is that one.
    @TaskLocal static var asked: UUID?

    /// Note that a command opens an editor, or go on with the one the
    /// current task was started for.
    ///
    /// - Parameter window: The message window it was given in; `nil` for the main window.
    /// - Returns: What `finish` takes, for `asked` while the command runs.
    func begin(in window: UUID?) -> UUID {
        if let asked = Self.asked {
            return asked
        }
        coming.removeAll(where: \.isOverdue)
        let editor: Coming = Coming(id: UUID(), window: window)
        coming.append(editor)
        countDown(editor.id)
        return editor.id
    }

    /// The editor the current task was to open is there, without the
    /// keyboard yet. Nothing changes when the user has turned to something
    /// else since, or when no command asked for it.
    ///
    /// - Parameter place: Where it is.
    func opens(_ place: EditorPlace) {
        guard let index = coming.firstIndex(where: { $0.id == Self.asked }) else {
            return
        }
        coming[index].place = place
        coming[index].isOverdue = false
        countDown(coming[index].id)
    }

    /// The command is over: when it opened nothing the keys are the window's again.
    ///
    /// - Parameter id: What `begin` returned.
    func finish(_ id: UUID) {
        coming.removeAll { $0.id == id && $0.place == nil }
    }

    /// The user chose something else: the keys are for that.
    func giveUp() {
        if !coming.isEmpty {
            coming = []
        }
        typed = [:]
    }

    /// An editor is gone, or has the keyboard already: nothing waits for it.
    ///
    /// - Parameter place: Where it was.
    func forget(_ place: EditorPlace) {
        coming.removeAll { $0.place == place }
        if case .window(let id) = place {
            typed[id] = nil
        }
    }

    /// Whether the next key in a window is meant for an editor to come. A
    /// compose window takes the keyboard from every window, a box only from its own.
    ///
    /// - Parameter window: The message window; `nil` for the main window.
    /// - Returns: `true` while a key there must act on nothing.
    func areExpected(in window: UUID?) -> Bool {
        coming.contains { !$0.isOverdue && Self.takesKeys($0, of: window) }
    }

    /// Keep a key for the editor asked for last.
    ///
    /// - Parameters:
    ///   - key: The key. The repeats of the key that gave the command type nothing.
    ///   - window: The message window it was pressed in; `nil` for the main window.
    func hold(_ key: HeldKey, in window: UUID?) {
        guard let index = coming.lastIndex(where: { !$0.isOverdue && Self.takesKeys($0, of: window) }),
            !key.isARepeat || coming[index].typed.last?.keyCode == key.keyCode
        else {
            return
        }
        coming[index].typed.append(key)
    }

    /// A reply box has the keyboard: nothing waits for it any more.
    ///
    /// - Parameter window: The message window it is in; `nil` for the main window.
    /// - Returns: What was typed for it meanwhile.
    func boxTookKeyboard(in window: UUID?) -> [HeldKey] {
        let place: EditorPlace = .box(inMessageWindow: window)
        return take { $0.place == place || $0.place == nil && $0.window == window }
    }

    /// A compose window has the keyboard. What was typed for it waits until its text has it.
    ///
    /// - Parameter id: The window.
    func windowTookKeyboard(_ id: UUID) {
        let keys: [HeldKey] = take { $0.place == .window(id) }
        if !keys.isEmpty {
            typed[id, default: []] += keys
        }
    }

    /// What was typed for a compose window whose text has the keyboard now.
    ///
    /// - Parameter id: The window.
    /// - Returns: The keys, once.
    func takeTyped(for id: UUID) -> [HeldKey] {
        typed.removeValue(forKey: id) ?? []
    }

    /// Whether an editor has the next key of a window.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - window: The message window; `nil` for the main window.
    /// - Returns: `true` when it does.
    private static func takesKeys(_ editor: Coming, of window: UUID?) -> Bool {
        switch editor.place {
        case .window:
            return true
        case .box(let its):
            return its == window
        case nil:
            return editor.window == window
        }
    }

    /// Remove editors.
    ///
    /// - Parameter isIt: Tells which.
    /// - Returns: The keys kept for them.
    private func take(_ isIt: (Coming) -> Bool) -> [HeldKey] {
        let keys: [HeldKey] = coming.filter(isIt).flatMap(\.typed)
        if coming.contains(where: isIt) {
            coming.removeAll(where: isIt)
        }
        return keys
    }

    /// Give the keys back to the window once `limit` has passed from now.
    /// What was typed is still the editor's, should it come after all.
    ///
    /// - Parameter id: The editor.
    private func countDown(_ id: UUID) {
        guard let index = coming.firstIndex(where: { $0.id == id }) else {
            return
        }
        coming[index].count += 1
        let count: Int = coming[index].count
        let limit: Duration = self.limit
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            if let self, let index = self.coming.firstIndex(where: { $0.id == id && $0.count == count }) {
                self.coming[index].isOverdue = true
            }
        }
    }
}

extension AppModel {
    /// The editors a command is opening.
    var editors: EditorsAhead {
        compose.editors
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
        let editor: UUID = editors.begin(in: messageWindows.focused?.id)
        let task: Task<Void, Never> = EditorsAhead.$asked.withValue(editor) { start() }
        return Task {
            await task.value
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
        let editor: UUID = editors.begin(in: messageWindows.focused?.id)
        let result: Result = await EditorsAhead.$asked.withValue(editor) { await work() }
        editors.finish(editor)
        return result
    }

    /// Open an editor's window within the click or key that asks for it.
    ///
    /// - Parameter open: Opens it.
    func openNow(_ open: () -> Void) {
        let editor: UUID = editors.begin(in: messageWindows.focused?.id)
        EditorsAhead.$asked.withValue(editor) { open() }
        editors.finish(editor)
    }

    /// Open a reply box, which is to have the keyboard.
    ///
    /// - Parameter quick: The box.
    func showBox(_ quick: QuickReplyModel) {
        quick.open()
        expectKeyboard(of: quick)
    }

    /// Note that a reply box opened, and is about to have the keyboard.
    ///
    /// - Parameter quick: The box.
    func expectKeyboard(of quick: QuickReplyModel) {
        editors.opens(
            .box(inMessageWindow: messageWindows.windows.first { $0.reader.quickReply === quick }?.id))
    }

    /// Whether a key pressed in a window is typed into the editor to come:
    /// one does, and no question, menu or picker is in front there.
    ///
    /// - Parameter window: The message window; `nil` for the main window.
    /// - Returns: `true` when the key is to be kept (`EditorsAhead.hold`).
    func keepsKeys(ofMessageWindow window: UUID?) -> Bool {
        editors.areExpected(in: window) && question(inMessageWindow: window) == nil
            && !questions.areExpected(in: window) && (window != nil || !isCovered)
    }
}
