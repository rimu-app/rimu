import KitteCore

/// One visible row of the threaded message list.
public enum ListItem: Hashable, Sendable {
    /// A list row (a conversation, or a single message), by its row id.
    case conversation(UInt64)
    /// A message of an expanded conversation, under its conversation row.
    case child(row: UInt64, message: UInt64)

    /// The id of the list row this item is or belongs to.
    public var rowID: UInt64 {
        switch self {
        case .conversation(let id):
            return id
        case .child(let row, _):
            return row
        }
    }
}

/// The threaded list's visible rows (Figma "Threaded list" 100:9774): each
/// list row, and under an expanded conversation one child per message,
/// oldest first. Also answers which rows have children and where `j`/`k`
/// move to. Pure: built from the loaded rows, the expanded conversations and
/// their loaded messages.
public struct ThreadedListRows: Equatable, Sendable {
    /// The visible rows, top to bottom.
    public let items: [ListItem]

    /// Flatten the list.
    ///
    /// - Parameters:
    ///   - rows: The loaded list rows, in order.
    ///   - conversations: Whether rows stand for conversations (search results do not).
    ///   - expanded: The expanded conversations, by thread id.
    ///   - children: The loaded messages of conversations, by thread id, oldest first.
    public init(rows: [MessageRow], conversations: Bool, expanded: Set<Int64>, children: [Int64: [MessageRow]]) {
        var items: [ListItem] = []
        for row in rows {
            items.append(.conversation(row.id))
            guard Self.hasChildren(row, conversations: conversations), expanded.contains(row.threadId),
                let messages = children[row.threadId]
            else {
                continue
            }
            items.append(contentsOf: messages.map { ListItem.child(row: row.id, message: $0.id) })
        }
        self.items = items
    }

    /// Whether a row can expand (and shows a disclosure chevron).
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - conversations: Whether rows stand for conversations.
    /// - Returns: `true` for a conversation of more than one message.
    public static func hasChildren(_ row: MessageRow, conversations: Bool) -> Bool {
        conversations && row.threadCount > 1
    }

    /// The row `delta` steps from a selection, clamped to the list.
    ///
    /// - Parameters:
    ///   - selection: The selected row; `nil` or a row no longer visible starts at the top.
    ///   - delta: Steps; positive moves down.
    /// - Returns: The target, or `nil` for an empty list.
    public func neighbour(of selection: ListItem?, by delta: Int) -> ListItem? {
        guard !items.isEmpty else {
            return nil
        }
        guard let selection, let index = items.firstIndex(of: selection) else {
            return items[0]
        }
        return items[min(max(index + delta, 0), items.count - 1)]
    }
}
