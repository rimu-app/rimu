import Foundation

/// The conversations selected in the message list beyond the cursor row:
/// a set of row ids and the anchor that ⇧j / ⇧k extend from. Pure; the
/// list order is passed in where it matters.
public struct ListSelection: Equatable, Sendable {
    /// The selected rows.
    public private(set) var ids: Set<UInt64> = []
    /// Where ⇧j / ⇧k / ⇧-click ranges start.
    public private(set) var anchor: UInt64?

    /// Create an empty selection.
    public init() {}

    /// How many rows are selected.
    public var count: Int {
        ids.count
    }

    /// Whether nothing is selected.
    public var isEmpty: Bool {
        ids.isEmpty
    }

    /// Whether a row is selected.
    ///
    /// - Parameter id: The row.
    /// - Returns: `true` when selected.
    public func contains(_ id: UInt64) -> Bool {
        ids.contains(id)
    }

    /// The selected rows in list order.
    ///
    /// - Parameter rows: The list's rows, in order.
    /// - Returns: The selected ones among them.
    public func ordered(in rows: [UInt64]) -> [UInt64] {
        rows.filter(ids.contains)
    }

    /// Toggle a row in or out (⌘-click, `x`). Starting a selection takes the
    /// cursor row along, so ⌘-clicking a second row selects both.
    ///
    /// - Parameters:
    ///   - id: The row.
    ///   - cursor: The cursor row, if any.
    public mutating func toggle(_ id: UInt64, cursor: UInt64?) {
        if ids.isEmpty, let cursor, cursor != id {
            ids.insert(cursor)
        }
        if ids.contains(id) {
            ids.remove(id)
        } else {
            ids.insert(id)
        }
        anchor = id
    }

    /// Select the rows from the cursor to a row, inclusive (⇧-click); replaces the selection.
    ///
    /// - Parameters:
    ///   - cursor: The cursor row (without one, only the clicked row).
    ///   - id: The clicked row.
    ///   - rows: The list's rows, in order.
    public mutating func selectRange(from cursor: UInt64?, to id: UInt64, rows: [UInt64]) {
        let start: UInt64 = cursor ?? id
        ids = Set(Self.range(start, id, in: rows))
        anchor = start
    }

    /// Move the cursor by some rows and select from the anchor to it (⇧j,
    /// ⇧k, ⇧↓, ⇧↑): moving back over rows shrinks the selection.
    ///
    /// - Parameters:
    ///   - cursor: The cursor row.
    ///   - delta: Rows to move (+1 down).
    ///   - rows: The list's rows, in order.
    /// - Returns: The new cursor row.
    public mutating func extend(cursor: UInt64?, by delta: Int, rows: [UInt64]) -> UInt64? {
        guard let cursor, let index = rows.firstIndex(of: cursor) else {
            return rows.first
        }
        if ids.isEmpty || anchor == nil || !rows.contains(anchor ?? 0) {
            anchor = cursor
        }
        let target: UInt64 = rows[min(max(index + delta, 0), rows.count - 1)]
        ids = Set(Self.range(anchor ?? cursor, target, in: rows))
        return target
    }

    /// Select every row (⌘A).
    ///
    /// - Parameter rows: The list's rows.
    public mutating func selectAll(_ rows: [UInt64]) {
        ids = Set(rows)
        anchor = rows.first
    }

    /// Clear the selection (Esc, a plain click or j / k).
    public mutating func clear() {
        ids = []
        anchor = nil
    }

    /// Drop rows that left the list (a reload).
    ///
    /// - Parameter rows: The rows still listed.
    public mutating func prune(_ rows: [UInt64]) {
        let present: Set<UInt64> = Set(rows)
        ids = ids.intersection(present)
        if let anchor, !present.contains(anchor) {
            self.anchor = nil
        }
    }

    /// Drop rows that a command moved, also those that stay listed as search results.
    ///
    /// - Parameter moved: The rows.
    public mutating func drop(_ moved: Set<UInt64>) {
        ids.subtract(moved)
        if let anchor, moved.contains(anchor) {
            self.anchor = nil
        }
    }

    /// Where the cursor goes after rows were removed. Mail is read from the
    /// bottom of the list up, so while an unread row remains above the removed
    /// ones the cursor steps up to the row just above them; otherwise it goes
    /// to the row after the last removed one, else the row before the first,
    /// else none.
    ///
    /// - Parameters:
    ///   - removed: The removed rows.
    ///   - rows: The list's rows before the removal, in order.
    ///   - unread: The rows that are unread.
    /// - Returns: The new cursor row.
    public static func cursorAfterRemoving(_ removed: Set<UInt64>, from rows: [UInt64], unread: Set<UInt64>) -> UInt64? {
        guard let first = rows.firstIndex(where: removed.contains), let last = rows.lastIndex(where: removed.contains) else {
            return nil
        }
        let above: ArraySlice<UInt64> = rows[..<first]
        if above.contains(where: unread.contains), let up = above.last {
            return up
        }
        if let after = rows[(last + 1)...].first(where: { !removed.contains($0) }) {
            return after
        }
        return above.last
    }

    /// The rows between two rows, inclusive, in list order.
    ///
    /// - Parameters:
    ///   - from: One end.
    ///   - to: The other end.
    ///   - rows: The list's rows.
    /// - Returns: The rows.
    private static func range(_ from: UInt64, _ to: UInt64, in rows: [UInt64]) -> [UInt64] {
        guard let start = rows.firstIndex(of: from), let end = rows.firstIndex(of: to) else {
            return [to]
        }
        return Array(rows[min(start, end)...max(start, end)])
    }
}
