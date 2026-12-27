import Foundation
import Observation

/// Keeps the open compose drafts and asks the UI to open their windows.
///
/// Each draft has its own window (`WindowGroup(for: UUID.self)`). Windows can
/// only be opened from a view, so the center queues requests that the main
/// window carries out. A sent draft stays registered until its undo window
/// has passed, so an undone send can reopen it intact.
@MainActor
@Observable
public final class ComposeCenter {
    /// Drafts by window id.
    public private(set) var models: [UUID: ComposeModel] = [:]
    /// Windows waiting to be opened by the view.
    public private(set) var pendingOpen: [UUID] = []
    /// The compose window that had the keyboard last (the palette's
    /// "Insert Template…" writes into it).
    public private(set) var activeID: UUID?
    /// The compose window that has the keyboard now, if one has.
    private(set) var keyboardID: UUID?
    /// How often a window was asked for.
    @ObservationIgnored private(set) var windowRequests: Int = 0
    /// The latest close of each window whose editor is still being written.
    @ObservationIgnored private var closings: [UUID: UUID] = [:]
    /// The editors a command is opening, these windows among them.
    @ObservationIgnored let editors: EditorsAhead = EditorsAhead()

    /// Every editor the app made, held weakly: compose windows, quick
    /// replies, and editors that closed and are still saving (their
    /// closing task keeps them alive until the save is done).
    @ObservationIgnored private var made: [WeakEditor] = []

    /// The saved drafts an operation owns right now: Undo of Cancel, a
    /// send from the draft's editor (which may first wait for a save and
    /// for attachments) or a discard. One operation owns a draft from
    /// its start to its end, and only it gives the draft back; nothing
    /// opens the draft in a new editor meanwhile. The value tells the
    /// owner from anyone else.
    @ObservationIgnored private var owners: [Int64: UUID] = [:]

    /// How many times each saved draft was written, deleted, sent or
    /// queued by Undo of Cancel. A read of a draft that began before
    /// such a change is told from one that began after by this count.
    @ObservationIgnored private var changedTimes: [Int64: Int] = [:]
    /// The saved drafts that are gone (`noteGone`).
    @ObservationIgnored private var gone: Set<Int64> = []
    /// The saved drafts the core kept when it deleted their account (`noteLeft`).
    @ObservationIgnored private var left: Set<Int64> = []
    /// The drafts without an account that an editor has or had (`noteKept`).
    @ObservationIgnored private var withoutAccount: Set<Int64> = []
    /// The editors kept after they closed because their last save
    /// failed: registered, with no window and no keyboard.
    @ObservationIgnored private var kept: Set<UUID> = []
    /// The sent messages that are being taken back (`beginTakingBack`), and
    /// whether their editor was to be let go of meanwhile.
    @ObservationIgnored private var takenBack: [Int64: Bool] = [:]

    /// A weak reference to an editor.
    private struct WeakEditor {
        /// The editor, while something still holds it.
        weak var model: ComposeModel?
    }

    /// Create an empty center.
    public init() {}

    /// Note an editor the app made, so it is found by its saved draft
    /// whether or not it has a window.
    ///
    /// - Parameter model: The editor.
    public func note(_ model: ComposeModel) {
        made.removeAll { $0.model == nil }
        made.append(WeakEditor(model: model))
        model.onClosed = { [weak self] in self?.boxClosed($0) }
    }

    /// A quick reply's box that was left has written what it holds: its
    /// editor is let go of, unless something is still being added to it or
    /// could not be (`awaitAdditions`). One whose text is saved nowhere, since that
    /// failed, gets a window, as a compose window does then (`windowClosed`).
    ///
    /// - Parameter model: The box's editor.
    private func boxClosed(_ model: ComposeModel) {
        if !awaitAdditions(of: model), model.isEditing, model.saveError != nil, model.savedDraftID == nil {
            open(model)
        }
    }

    /// Take a saved draft for one operation (Undo of Cancel, a send or
    /// a discard).
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: The owner's token, to give the draft back with; `nil`
    ///   when another operation owns the draft, and nothing changed.
    public func take(_ draftID: Int64) -> UUID? {
        guard owners[draftID] == nil else {
            return nil
        }
        let token: UUID = UUID()
        owners[draftID] = token
        return token
    }

    /// Give a saved draft back at the end of the operation that took it.
    /// A token that is not the owner's changes nothing.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft.
    ///   - token: What `take(_:)` returned.
    public func giveBack(_ draftID: Int64, _ token: UUID) {
        if owners[draftID] == token {
            owners[draftID] = nil
        }
    }

    /// Note that a saved draft was deleted, sent or queued through the
    /// app. The store never uses an id again.
    ///
    /// - Parameter draftID: The saved draft.
    public func noteGone(_ draftID: Int64) {
        gone.insert(draftID)
    }

    /// Whether a saved draft is gone (`noteGone`), whatever a list read
    /// before still says.
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: `true` once it was deleted, sent or queued.
    public func isGone(_ draftID: Int64) -> Bool {
        gone.contains(draftID)
    }

    /// Note the saved drafts the core kept without an account as it deleted theirs.
    ///
    /// - Parameter draftIDs: Their ids.
    func noteLeft(_ draftIDs: [Int64]) {
        left.formUnion(draftIDs)
    }

    /// Whether the core kept a saved draft as it deleted its account.
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: `true` also when it was saved, sent or thrown away since.
    func isLeft(_ draftID: Int64) -> Bool {
        left.contains(draftID)
    }

    /// Note that the core keeps a draft without an account that an editor here has.
    ///
    /// - Parameter draftID: Its id.
    func noteKept(_ draftID: Int64) {
        withoutAccount.insert(draftID)
    }

    /// Whether a draft the core keeps, or kept, without an account got an
    /// editor since the app started. It needs no other, whatever became of it.
    ///
    /// - Parameter draftID: Its id.
    /// - Returns: `true` once `noteKept` was called for it.
    func hasKept(_ draftID: Int64) -> Bool {
        withoutAccount.contains(draftID)
    }

    /// Wait for every first save that is running: an editor whose
    /// draft has no id yet may have made a saved draft whose id has not
    /// reached it. Afterwards that editor is found by the id, or owns it.
    public func firstSavesFinished() async {
        for editor in made.compactMap(\.model) where editor.savedDraftID == nil {
            await editor.saveFinished()
        }
    }

    /// Note that a saved draft was written, deleted, sent or queued by
    /// Undo of Cancel: what was read of it before is old.
    ///
    /// - Parameter draftID: The saved draft.
    public func noteChanged(_ draftID: Int64) {
        changedTimes[draftID, default: 0] += 1
    }

    /// How many times a saved draft was changed so far (`noteChanged`).
    /// Whoever reads a draft to open it takes this before the read and
    /// reads again when it is another number afterwards.
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: The count.
    public func timesChanged(_ draftID: Int64) -> Int {
        changedTimes[draftID, default: 0]
    }

    /// Wait until no editor of a saved draft is still closing: a quick
    /// reply whose reader moved on writes what it holds in a task of its
    /// own, and a read of the draft before that ends would miss it.
    ///
    /// - Parameter draftID: The saved draft.
    public func closingFinished(ofDraft draftID: Int64) async {
        for editor in editors(ofDraft: draftID) {
            await editor.closeFinished()
        }
    }

    /// Wait until every editor that is closing has written what it holds.
    public func closingFinished() async {
        for editor in made.compactMap(\.model) {
            await editor.closeFinished()
        }
    }

    /// The editors whose box was left (`ComposeModel.beginClose`) and that
    /// are still there, as while they write what they hold.
    var leftEditors: [ComposeModel] {
        made.compactMap(\.model).filter { $0.closing != nil }
    }

    /// The editors that are saving or sending something that may be stored
    /// nowhere yet, also those that nothing shows any more.
    var storingEditors: [ComposeModel] {
        made.compactMap(\.model).filter(\.isStoring)
    }

    /// The editor a message in the Outbox was sent from.
    ///
    /// - Parameter outboxID: The message.
    /// - Returns: The editor, while something still holds it.
    func editor(sentAs outboxID: Int64) -> ComposeModel? {
        made.compactMap(\.model).first { $0.phase == .sent(outboxID: outboxID) }
    }

    /// Note that a sent message is being taken back: its editor stays,
    /// however long the answer takes, as the text is nowhere else once the
    /// core has cancelled the message.
    ///
    /// - Parameter outboxID: The message.
    func beginTakingBack(_ outboxID: Int64) {
        takenBack[outboxID] = false
    }

    /// Note the answer to `beginTakingBack`. When the message was not taken
    /// back, its editor goes now if it was to go meanwhile.
    ///
    /// - Parameters:
    ///   - outboxID: The message.
    ///   - isTakenBack: Whether it was taken back: its editor stays.
    func endTakingBack(_ outboxID: Int64, isTakenBack: Bool) {
        if takenBack.removeValue(forKey: outboxID) == true, !isTakenBack {
            forget(sentAs: outboxID)
        }
    }

    /// Let go of the editor of a sent message that needs it no more. It
    /// belongs to the message it was sent as last: one that is written again,
    /// was sent again since or whose message is being taken back stays.
    ///
    /// - Parameter outboxID: The message.
    func forget(sentAs outboxID: Int64) {
        guard takenBack[outboxID] == nil else {
            takenBack[outboxID] = true
            return
        }
        if let editor = editor(sentAs: outboxID) {
            remove(editor.id)
        }
    }

    /// Some editors in the order the app made them.
    ///
    /// - Parameter editors: The editors, some perhaps twice.
    /// - Returns: Each editor once, the oldest first.
    func inOrderMade(_ editors: [ComposeModel]) -> [ComposeModel] {
        let ids: Set<UUID> = Set(editors.map(\.id))
        return made.compactMap(\.model).filter { ids.contains($0.id) }
    }

    /// Keep an editor that closed with a save that failed, or while
    /// something is still being added to it: it stays
    /// registered, so opening its draft brings the text back and Undo of
    /// Cancel saves it first, but it has no window, so it is not where
    /// "Insert Template…" writes.
    ///
    /// - Parameter model: The editor.
    public func keepUnsaved(_ model: ComposeModel) {
        models[model.id] = model
        kept.insert(model.id)
        if activeID == model.id {
            activeID = nil
        }
    }

    /// Whether an editor is kept without a window (`keepUnsaved`).
    ///
    /// - Parameter id: The editor's id.
    /// - Returns: `true` for an editor that closed with a save that failed,
    ///   or while something is still being added to it.
    public func isKept(_ id: UUID) -> Bool {
        kept.contains(id)
    }

    /// Whether an editor's window is closed and what it holds is still being written.
    ///
    /// - Parameter id: The window id.
    /// - Returns: `true` until that is done or the window is asked for again.
    func isClosing(_ id: UUID) -> Bool {
        closings[id] != nil
    }

    /// A compose window closed: its editor leaves the screen, writes
    /// what it holds, and is forgotten or kept (`windowClosed`). One that
    /// something is still being added to, or was while it was written, is
    /// forgotten after that (`awaitAdditions`). What the user saw of it is
    /// noted here, not in the task: a file being read can fail before that runs.
    ///
    /// - Parameter model: The window's editor.
    /// - Returns: The writing and what follows it.
    @discardableResult
    public func beginClosingWindow(_ model: ComposeModel) -> Task<Void, Never> {
        editors.forget(model.id)
        model.noteLeft()
        model.failuresWhenLeft = model.failedAdditions
        model.beginWork(.saving)
        let close: UUID = UUID()
        closings[model.id] = close
        let closing: Task<Void, Never> = Task { @MainActor in
            await model.windowDidClose()
            // Asked for again meanwhile, the window is there, and its editor stays.
            if closings[model.id] == close {
                closings[model.id] = nil
                if !awaitAdditions(of: model) {
                    windowClosed(model.id)
                }
            }
            model.endWork(.saving)
        }
        return closing
    }

    /// Close a compose window (`beginClosingWindow`) and wait until its editor is written.
    ///
    /// - Parameter model: The window's editor.
    public func closeWindow(_ model: ComposeModel) async {
        await beginClosingWindow(model).value
    }

    /// Keep an editor nothing shows any more while a file, an image or a
    /// template is still being added to it, so that a quit waits for that
    /// too, and then write it and forget it. The same for one that changed
    /// while it was written: its saved draft lacks that. When something could not be
    /// added its window opens again, where the line under the text says so,
    /// next to the error of a save that failed too.
    ///
    /// - Parameter model: The editor, which has written what it held.
    /// - Returns: Whether it is kept; `false` when the saved draft has
    ///   everything, or its text could not be saved and nothing else is
    ///   open, or it is saved nowhere, which `windowClosed` deals with.
    @discardableResult
    func awaitAdditions(of model: ComposeModel) -> Bool {
        guard model.isUnfinishedAfterClose, model.saveError == nil || model.savedDraftID != nil else {
            return false
        }
        let id: UUID = model.id
        keepUnsaved(model)
        Task { @MainActor [weak self] in
            // Its window may open again meanwhile, whose editor then goes on with it.
            while self?.isKept(id) == true, model.isUnfinishedAfterClose {
                if model.isAdding {
                    model.insertWithoutEditor()
                    try? await Task.sleep(for: .milliseconds(20))
                    if model.saveError != nil, !model.isAdding {
                        // What arrived is written too, with the text that could not be saved before.
                        await model.windowDidClose()
                    }
                } else if model.hasFailedAddition(since: model.failuresSeen) {
                    self?.requestWindow(id)
                    return
                } else {
                    await model.windowDidClose()
                }
            }
            guard let self, self.isKept(id) else {
                return
            }
            self.windowClosed(id)
        }
        return true
    }

    /// Forget a kept editor that has nothing unsaved any more (its save
    /// or deletion worked when tried again).
    ///
    /// - Parameter id: The editor's id.
    public func forgetIfSettled(_ id: UUID) {
        guard kept.contains(id), let model = models[id], model.saveError == nil, !model.isAdding,
            model.savedDraftID == nil || !model.hasUnsavedEdit
        else {
            return
        }
        remove(id)
    }

    /// Whether an operation owns a saved draft right now (`take(_:)`).
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: `true` from the start of that operation to its end.
    public func isQueueing(_ draftID: Int64) -> Bool {
        owners[draftID] != nil
    }

    /// The editors that hold a saved draft: a compose window, a quick
    /// reply's box (open or closed), or one that closed and is still
    /// saving.
    ///
    /// - Parameter draftID: The saved draft.
    /// - Returns: The editors, in the order they were made.
    public func editors(ofDraft draftID: Int64) -> [ComposeModel] {
        made.compactMap(\.model).filter { $0.savedDraftID == draftID }
    }

    /// The draft for a window.
    ///
    /// - Parameter id: The window id.
    /// - Returns: The model, or `nil` when the draft is gone (a restored window).
    public func model(for id: UUID) -> ComposeModel? {
        models[id]
    }

    /// Register a draft and ask for its window.
    ///
    /// - Parameter model: The draft.
    public func open(_ model: ComposeModel) {
        models[model.id] = model
        requestWindow(model.id)
    }

    /// Register a draft without asking for a window (a quick reply being
    /// sent, so an undone send can find it).
    ///
    /// - Parameter model: The draft.
    public func track(_ model: ComposeModel) {
        models[model.id] = model
    }

    /// Ask for a registered draft's window again (after an undone send).
    ///
    /// - Parameter id: The window id.
    public func requestWindow(_ id: UUID) {
        guard models[id] != nil else {
            return
        }
        kept.remove(id)
        closings[id] = nil
        windowRequests += 1
        if id != keyboardID {
            editors.opens(.window(id))
        }
        if !pendingOpen.contains(id) {
            pendingOpen.append(id)
        }
    }

    /// Hand the queued window requests to the view and clear them. The
    /// windows show what could not be added to their drafts.
    ///
    /// - Returns: The window ids to open, oldest first.
    public func takePendingOpen() -> [UUID] {
        let pending: [UUID] = pendingOpen
        pendingOpen = []
        for id in pending {
            models[id]?.failuresWhenLeft = nil
        }
        return pending
    }

    /// Note that a compose window took the keyboard.
    ///
    /// - Parameter id: The window id.
    public func windowBecameKey(_ id: UUID) {
        if models[id] != nil {
            activeID = id
            keyboardID = id
            editors.windowTookKeyboard(id)
        }
    }

    /// Note that a compose window no longer has the keyboard: another window
    /// took it, or this one is gone. Only clears it when it is still that
    /// window's, so the order in which two windows report a change between
    /// them does not matter.
    ///
    /// - Parameter id: The window id.
    public func windowLostKeyboard(_ id: UUID) {
        if keyboardID == id {
            keyboardID = nil
        }
    }

    /// Whether a compose window has the keyboard: the menus then leave the
    /// mail behind it alone (`AppModel.menuEnables`).
    public var hasKeyboard: Bool {
        keyboardID != nil
    }

    /// The draft of the compose window that had the keyboard last, while it
    /// is still being written.
    public var active: ComposeModel? {
        guard let id = activeID, let model = models[id], !model.isDiscarded else {
            return nil
        }
        switch model.phase {
        case .editing:
            return model
        case .sending, .sent:
            return nil
        }
    }

    /// Forget a draft (discarded, or sent and past its undo window).
    ///
    /// - Parameter id: The window id.
    public func remove(_ id: UUID) {
        models[id] = nil
        kept.remove(id)
        if activeID == id {
            activeID = nil
        }
        windowLostKeyboard(id)
        editors.forget(id)
        pendingOpen.removeAll { $0 == id }
    }

    /// Forget a draft when its window closed without sending; a discarded
    /// draft stays registered so its undo can reopen the window, and so
    /// does a saved draft whose last save failed: the window holds text
    /// the saved draft does not, which opening the draft again brings
    /// back and Undo of Cancel saves before it queues anything. A draft
    /// that was never saved is nowhere else, so its window opens again,
    /// with the error in its bottom bar.
    ///
    /// - Parameter id: The window id.
    public func windowClosed(_ id: UUID) {
        editors.forget(id)
        guard let model = models[id], !model.isDiscarded else {
            return
        }
        switch model.phase {
        case .editing:
            if model.saveError != nil {
                if model.savedDraftID != nil {
                    keepUnsaved(model)
                } else {
                    requestWindow(id)
                }
                return
            }
            remove(id)
        case .sending, .sent:
            return
        }
    }
}
