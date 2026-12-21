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

    /// Create an empty center.
    public init() {}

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
        guard models[id] != nil, !pendingOpen.contains(id) else {
            return
        }
        pendingOpen.append(id)
    }

    /// Hand the queued window requests to the view and clear them.
    ///
    /// - Returns: The window ids to open, oldest first.
    public func takePendingOpen() -> [UUID] {
        let pending: [UUID] = pendingOpen
        pendingOpen = []
        return pending
    }

    /// Note that a compose window took the keyboard.
    ///
    /// - Parameter id: The window id.
    public func windowBecameKey(_ id: UUID) {
        if models[id] != nil {
            activeID = id
        }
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
        if activeID == id {
            activeID = nil
        }
        pendingOpen.removeAll { $0 == id }
    }

    /// Have every registered window on a saved draft write what it holds,
    /// and wait for those saves (and any save of theirs already running).
    /// A window that closed stays registered until its last save is done,
    /// so this also waits for a close that is still saving.
    ///
    /// - Parameter draftID: The saved draft.
    public func settleSaves(ofDraft draftID: Int64) async {
        let windows: [ComposeModel] = models.values.filter { $0.savedDraftID == draftID }
        for window in windows {
            await window.settleSave()
        }
    }

    /// Forget a draft when its window closed without sending; a discarded
    /// draft stays registered so its undo can reopen the window.
    ///
    /// - Parameter id: The window id.
    public func windowClosed(_ id: UUID) {
        guard let model = models[id], !model.isDiscarded else {
            return
        }
        switch model.phase {
        case .editing:
            remove(id)
        case .sending, .sent:
            return
        }
    }
}
