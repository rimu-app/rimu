import Foundation
import Observation
import KitteCore

/// The open Move picker: what is being moved, the account's destinations,
/// the typed filter and the highlighted row.
@MainActor
@Observable
public final class MovePickerModel {
    /// The conversations to move, in list order.
    public let rows: [MessageRow]
    /// The account's name (the header).
    public let accountName: String
    /// The account's sidebar position (picks its icon).
    public let accountIndex: Int
    /// Every destination, in order.
    public let destinations: [MoveDestination]
    /// The typed filter.
    public var query: String = "" {
        didSet {
            if query != oldValue {
                highlighted = 0
            }
        }
    }
    /// The highlighted row in `results`.
    public private(set) var highlighted: Int = 0

    /// Open the picker.
    ///
    /// - Parameters:
    ///   - rows: The conversations to move.
    ///   - accountName: Their account's name.
    ///   - accountIndex: Its sidebar position.
    ///   - destinations: Where they can go.
    public init(rows: [MessageRow], accountName: String, accountIndex: Int, destinations: [MoveDestination]) {
        self.rows = rows
        self.accountName = accountName
        self.accountIndex = accountIndex
        self.destinations = destinations
    }

    /// "Move N conversations to…".
    public var prompt: String {
        MovePicker.prompt(count: rows.count)
    }

    /// The destinations matching the filter.
    public var results: [MoveDestination] {
        MovePicker.filter(destinations, query: query)
    }

    /// The highlighted destination, if any.
    public var selected: MoveDestination? {
        let list: [MoveDestination] = results
        return list.indices.contains(highlighted) ? list[highlighted] : nil
    }

    /// Move the highlight (Up -1, Down +1), stopping at the ends.
    ///
    /// - Parameter delta: Rows to move.
    public func move(by delta: Int) {
        let count: Int = results.count
        guard count > 0 else {
            return
        }
        highlighted = min(max(highlighted + delta, 0), count - 1)
    }

    /// Highlight a row (the pointer is over it).
    ///
    /// - Parameter index: Its position in `results`.
    public func highlight(_ index: Int) {
        highlighted = index
    }
}
