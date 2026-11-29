import Foundation

/// How a conversation opens: which messages fold into the "Older messages"
/// row, which are collapsed rows and which are expanded, oldest first.
public struct ThreadFoldPlan: Equatable, Sendable {
    /// Messages behind the "Older messages" row.
    public let folded: [UInt64]
    /// Messages shown as one-line rows.
    public let collapsed: [UInt64]
    /// Messages shown expanded.
    public let expanded: [UInt64]

    /// Make a plan.
    ///
    /// - Parameters:
    ///   - folded: The folded messages.
    ///   - collapsed: The collapsed rows.
    ///   - expanded: The expanded messages.
    public init(folded: [UInt64], collapsed: [UInt64], expanded: [UInt64]) {
        self.folded = folded
        self.collapsed = collapsed
        self.expanded = expanded
    }
}

/// The rule for opening long threads (design "Reading view" 11:581):
/// - Opened on a message (a search hit, a child row): that message expands.
///   Otherwise every unread message expands, or the newest when all are read.
/// - Messages before the first expanded one (and before any unread one,
///   since unread messages never fold) fold when there are more than three
///   of them: all but the one just before it, which stays a collapsed row.
/// - Every other message is a collapsed row.
public enum ThreadFolding {
    /// Fold only when more than this many messages come before.
    public static let threshold: Int = 3

    /// A message of the thread as the rule sees it.
    public struct Item: Equatable, Sendable {
        /// The message.
        public let id: UInt64
        /// Whether it is read.
        public let isRead: Bool

        /// Describe a message.
        ///
        /// - Parameters:
        ///   - id: The message.
        ///   - isRead: Whether it is read.
        public init(id: UInt64, isRead: Bool) {
            self.id = id
            self.isRead = isRead
        }
    }

    /// The plan for a conversation.
    ///
    /// - Parameters:
    ///   - messages: The messages, oldest first.
    ///   - opened: The message it was opened on, if any (ignored when not in the thread).
    /// - Returns: Folded, collapsed and expanded messages.
    public static func plan(_ messages: [Item], opened: UInt64?) -> ThreadFoldPlan {
        guard !messages.isEmpty else {
            return ThreadFoldPlan(folded: [], collapsed: [], expanded: [])
        }
        let openedIndex: Int? = opened.flatMap { id in messages.firstIndex { $0.id == id } }
        let firstUnread: Int? = messages.firstIndex { !$0.isRead }
        let expanded: [UInt64]
        let boundary: Int
        if let openedIndex {
            expanded = [messages[openedIndex].id]
            boundary = min(openedIndex, firstUnread ?? openedIndex)
        } else if let firstUnread {
            expanded = messages.filter { !$0.isRead }.map(\.id)
            boundary = firstUnread
        } else {
            expanded = [messages[messages.count - 1].id]
            boundary = messages.count - 1
        }
        let folded: [UInt64] = boundary > threshold ? messages[0..<(boundary - 1)].map(\.id) : []
        let shown: Set<UInt64> = Set(folded).union(expanded)
        let collapsed: [UInt64] = messages.map(\.id).filter { !shown.contains($0) }
        return ThreadFoldPlan(folded: folded, collapsed: collapsed, expanded: expanded)
    }
}
