import Foundation
import Observation

/// Keeps the conversations open in windows of their own and asks the UI to
/// open those windows.
///
/// Each window shows one conversation exactly as a mail tab does, over its
/// own reader, so a window is a `MailTab` outside the tab bar. Windows can
/// only be opened from a view, so the center queues requests that the main
/// window carries out (`WindowGroup(for: UUID.self)`, keyed by the tab's id;
/// asking again for an open window brings it to the front). `focused` is the
/// window with the keyboard: commands act on its conversation while it is set.
@MainActor
@Observable
public final class MessageWindowCenter {
    /// The open windows' conversations, in opening order.
    public private(set) var windows: [MailTab] = []
    /// Windows waiting to be opened or brought forward by the view.
    public private(set) var pendingOpen: [UUID] = []
    /// The conversation of the message window that has the keyboard, if one has.
    public private(set) var focused: MailTab?

    /// Create a center with no windows.
    public init() {}

    /// The conversation of a window.
    ///
    /// - Parameter id: The window id.
    /// - Returns: The conversation, or `nil` when it is gone (closed, or a window restored at launch).
    public func window(for id: UUID) -> MailTab? {
        windows.first { $0.id == id }
    }

    /// The open window showing a conversation.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The window's conversation, if any.
    public func window(forThread threadID: Int64) -> MailTab? {
        windows.first { $0.threadID == threadID }
    }

    /// Whether a conversation is shown in a message window (not a tab).
    ///
    /// - Parameter window: The conversation.
    /// - Returns: `true` when it is one of the open windows.
    public func contains(_ window: MailTab) -> Bool {
        windows.contains { $0 === window }
    }

    /// Register a conversation and ask for its window.
    ///
    /// - Parameter window: The conversation.
    public func open(_ window: MailTab) {
        if !contains(window) {
            window.reader.messageWindow = window.id
            windows.append(window)
        }
        requestWindow(window.id)
    }

    /// Ask for a registered window: it opens, or comes to the front when it is open.
    ///
    /// - Parameter id: The window id.
    public func requestWindow(_ id: UUID) {
        guard window(for: id) != nil, !pendingOpen.contains(id) else {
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

    /// Forget a conversation; its window, seeing it gone, closes itself.
    ///
    /// - Parameter window: The conversation.
    public func close(_ window: MailTab) {
        windowClosed(window.id)
    }

    /// Forget a window that closed (or is to close), and its keyboard focus.
    ///
    /// - Parameter id: The window id.
    public func windowClosed(_ id: UUID) {
        // The window's reader goes with it: its quick reply saves what it holds.
        windows.first { $0.id == id }?.reader.dropQuickReply()
        windows.removeAll { $0.id == id }
        pendingOpen.removeAll { $0 == id }
        if focused?.id == id {
            focused = nil
        }
    }

    /// A message window got the keyboard.
    ///
    /// - Parameter id: The window id; ignored when the window is gone.
    public func focus(_ id: UUID) {
        guard let window = window(for: id) else {
            return
        }
        focused = window
    }

    /// A message window lost the keyboard. Only clears the focus when it is
    /// still that window's, so the order in which two windows report a
    /// change between them does not matter.
    ///
    /// - Parameter id: The window id.
    public func blur(_ id: UUID) {
        if focused?.id == id {
            focused = nil
        }
    }
}
