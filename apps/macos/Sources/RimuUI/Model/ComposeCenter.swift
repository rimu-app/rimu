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

    /// Forget a draft (discarded, or sent and past its undo window).
    ///
    /// - Parameter id: The window id.
    public func remove(_ id: UUID) {
        models[id] = nil
        pendingOpen.removeAll { $0 == id }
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
