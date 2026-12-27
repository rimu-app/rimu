import Foundation

/// The rows of a search that were moved to another folder while it is shown.
/// They can stay listed, because most searches find mail in any folder, but
/// the cursor does not go to them by itself: it is done with them.
struct SearchMoves {
    /// Some rows moved together.
    private struct Move {
        /// The core's actions, by which Undo names it.
        let actions: Set<Int64>
        /// The rows.
        let rows: Set<UInt64>
    }

    /// The moves that were not taken back.
    private var moves: [Move] = []

    /// Every row moved.
    var rows: Set<UInt64> {
        moves.reduce(into: []) { $0.formUnion($1.rows) }
    }

    /// Remember a move.
    ///
    /// - Parameters:
    ///   - rows: The rows moved.
    ///   - actions: The core's actions; without any nothing was moved.
    mutating func note(_ rows: Set<UInt64>, by actions: [Int64]) {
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

    /// Forget all of them, for another list.
    mutating func clear() {
        moves = []
    }
}
