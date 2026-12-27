import RimuCore

/// The rows of a search that were moved to another folder while it is shown.
/// They can stay listed, because most searches find mail in any folder, but
/// the cursor does not go to them by itself: it is done with them.
struct SearchMoves {
    /// Some rows moved together.
    private struct Move {
        /// The core's actions, by which Undo names it.
        let actions: Set<Int64>
        /// The rows, each with the mailboxes a copy of it was moved from.
        var rows: [UInt64: Set<Int64>]
    }

    /// The moves that were not taken back.
    private var moves: [Move] = []

    /// Every row moved.
    var rows: Set<UInt64> {
        moves.reduce(into: []) { $0.formUnion($1.rows.keys) }
    }

    /// Remember a move.
    ///
    /// - Parameters:
    ///   - rows: The rows moved, each with the mailboxes a copy of it was moved from.
    ///   - actions: The core's actions; without any nothing was moved.
    mutating func note(_ rows: [UInt64: Set<Int64>], by actions: [Int64]) {
        if !actions.isEmpty {
            moves.append(Move(actions: Set(actions), rows: rows))
        }
    }

    /// Forget the move that Undo took back.
    ///
    /// - Parameter actions: The core's actions.
    mutating func forget(_ actions: [Int64]) {
        moves.removeAll { !$0.actions.isDisjoint(with: actions) }
    }

    /// Forget the part of a move that Undo took back, when it came too late
    /// for the rest: the rows with a copy again where one was moved from.
    ///
    /// - Parameters:
    ///   - actions: The core's actions.
    ///   - rows: The rows listed, read after the Undo. Of one that is not
    ///     listed any more the move is kept.
    /// - Returns: The rows of that part.
    mutating func forgetReturned(_ actions: [Int64], in rows: [MessageRow]) -> Set<UInt64> {
        let places: [UInt64: Set<Int64>] = Dictionary(rows.map { ($0.id, Set($0.mailboxIds)) }) { first, _ in first }
        var returned: Set<UInt64> = []
        for index in moves.indices where !moves[index].actions.isDisjoint(with: actions) {
            for (id, before) in moves[index].rows where places[id]?.isSuperset(of: before) == true {
                moves[index].rows[id] = nil
                returned.insert(id)
            }
        }
        return returned
    }

    /// Forget all of them, for another list.
    mutating func clear() {
        moves = []
    }
}
