import Foundation
import Observation
import ShideCore

/// One mail tab: a single message with its own reader, the messages of its
/// thread (for the thread strip and panel) and whether the panel is open.
///
/// Showing another message of the thread (`n`/`p`, a panel row) replaces the
/// message in the same tab. Each show returns the message it expanded, so
/// the caller can mark exactly that one read.
@MainActor
@Observable
public final class MailTab: Identifiable {
    /// A stable identity for the tab bar.
    public let id: UUID = UUID()
    /// The list row the tab was opened from (opening it again focuses this tab).
    public let originRowID: UInt64
    /// Whether that row stood for a conversation (actions then act on the whole thread).
    public let isConversation: Bool
    /// The tab's own reader; it shows one message at a time.
    public let reader: ReaderModel
    /// The thread's messages, oldest first; just the message when it has no thread.
    public private(set) var thread: [MessageRow]
    /// The message shown.
    public private(set) var currentID: UInt64
    /// Whether the thread panel is open.
    public private(set) var isThreadPanelOpen: Bool = false

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create a tab for a list row; call `load()` to fill it.
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - conversation: Whether the row stands for a conversation.
    ///   - service: The mail core.
    public init(row: MessageRow, conversation: Bool, service: MailService) {
        self.originRowID = row.id
        self.isConversation = conversation
        self.thread = [row]
        self.currentID = row.id
        self.service = service
        self.reader = ReaderModel(service: service)
    }

    /// The message shown, as a row.
    public var current: MessageRow? {
        thread.first { $0.id == currentID }
    }

    /// The shown message's index in the thread (0 is the oldest).
    public var position: Int {
        thread.firstIndex { $0.id == currentID } ?? 0
    }

    /// Whether the thread has more than one message (the strip and panel show then).
    public var hasThread: Bool {
        thread.count > 1
    }

    /// The tab's title: the shown message's subject.
    public var title: String {
        current.map(MessageFormatting.subject(of:)) ?? ""
    }

    /// Load the thread (also for a search hit, whose row stands for one
    /// message) and show, for a conversation row, its first unread message,
    /// else the row's message.
    ///
    /// - Returns: The message expanded, to be marked read.
    @discardableResult
    public func load() async -> [MessageRow] {
        if let row = current {
            let service: MailService = self.service
            let threadID: Int64 = row.threadId
            if let loaded = try? await Background.run({ try service.threadMessages(threadId: threadID) }), !loaded.isEmpty {
                thread = loaded
            }
        }
        let firstUnread: MessageRow? = isConversation ? thread.first { !$0.isRead } : nil
        let start: MessageRow? = firstUnread ?? thread.first { $0.id == originRowID } ?? thread.last
        guard let start else {
            return []
        }
        return await show(start.id)
    }

    /// Show one message of the thread in this tab.
    ///
    /// - Parameter id: The message; ignored when it is not in the thread.
    /// - Returns: The message expanded, to be marked read.
    @discardableResult
    public func show(_ id: UInt64) async -> [MessageRow] {
        guard let row = thread.first(where: { $0.id == id }) else {
            return []
        }
        currentID = id
        return await reader.show(row, conversation: false)
    }

    /// Show the next or previous message of the thread; stops at the ends.
    ///
    /// - Parameter delta: Steps; positive moves to newer messages.
    /// - Returns: The message expanded, or nothing at an end.
    @discardableResult
    public func step(by delta: Int) async -> [MessageRow] {
        let target: Int = min(max(position + delta, 0), thread.count - 1)
        guard target != position else {
            return []
        }
        return await show(thread[target].id)
    }

    /// Open or close the thread panel.
    public func toggleThreadPanel() {
        isThreadPanelOpen.toggle()
    }

    /// Record a read state change of some of the thread's messages.
    ///
    /// - Parameters:
    ///   - ids: The messages.
    ///   - read: The new state.
    public func setRead(_ ids: [UInt64], read: Bool) {
        let changed: Set<UInt64> = Set(ids)
        for index in thread.indices where changed.contains(thread[index].id) {
            thread[index].isRead = read
        }
        reader.setRead(ids, read: read)
    }

    /// Change the shown message's flags (a star) and show the change.
    ///
    /// - Parameter change: The change to its row.
    public func updateCurrent(_ change: (inout MessageRow) -> Void) {
        guard let index = thread.firstIndex(where: { $0.id == currentID }) else {
            return
        }
        change(&thread[index])
        reader.refresh(thread[index])
    }
}
