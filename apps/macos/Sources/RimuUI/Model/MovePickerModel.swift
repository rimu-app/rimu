import Foundation
import Observation
import RimuCore

/// The open Move or Label picker: what is being moved or labelled, the
/// account's destinations, the typed filter and the highlighted row.
@MainActor
@Observable
public final class MovePickerModel {
    /// What choosing a row does.
    public enum Purpose: Equatable, Sendable {
        /// Move the conversations there (`v`).
        case move
        /// Add the label, or take it off when every conversation has it (`l`, Gmail).
        case label
    }

    /// What Enter or a click picks.
    public enum Choice: Equatable, Sendable {
        /// An existing folder or label.
        case destination(MoveDestination)
        /// A new folder or label with this name (nothing matched the typed text).
        case create(name: String)
    }

    /// What choosing a row does.
    public let purpose: Purpose
    /// The conversations to move or label, in list order.
    public let rows: [MessageRow]
    /// The account.
    public let accountID: Int64
    /// The account's name (the header).
    public let accountName: String
    /// The account's sidebar position (picks its icon).
    public let accountIndex: Int
    /// Every destination, in order.
    public private(set) var destinations: [MoveDestination]
    /// The labels every conversation already has (their rows show a check).
    public let checked: Set<Int64>
    /// Where the picker was opened: what is chosen in it acts on that place.
    let place: CommandPlace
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
    ///   - purpose: Move or label.
    ///   - rows: The conversations.
    ///   - accountID: Their account.
    ///   - accountName: Its name.
    ///   - accountIndex: Its sidebar position.
    ///   - destinations: Where they can go, or the labels they can take.
    ///   - checked: The labels every conversation already has.
    ///   - place: Where it is opened.
    init(
        purpose: Purpose = .move, rows: [MessageRow], accountID: Int64, accountName: String, accountIndex: Int,
        destinations: [MoveDestination], checked: Set<Int64> = [], place: CommandPlace
    ) {
        self.purpose = purpose
        self.rows = rows
        self.accountID = accountID
        self.accountName = accountName
        self.accountIndex = accountIndex
        self.destinations = destinations
        self.checked = checked
        self.place = place
    }

    /// "Move N conversations to…" or "Label N conversations…".
    public var prompt: String {
        switch purpose {
        case .move:
            return MovePicker.prompt(count: rows.count)
        case .label:
            return MovePicker.labelPrompt(count: rows.count)
        }
    }

    /// The destinations matching the filter.
    public var results: [MoveDestination] {
        MovePicker.filter(destinations, query: query)
    }

    /// The name offered as "Create “name”": the typed text when nothing matches.
    public var createName: String? {
        MovePicker.nameToCreate(query: query, matches: results.count)
    }

    /// The highlighted destination, if any.
    public var selected: MoveDestination? {
        let list: [MoveDestination] = results
        return list.indices.contains(highlighted) ? list[highlighted] : nil
    }

    /// What Enter picks: the highlighted destination, else the create row.
    public var choice: Choice? {
        if let selected {
            return .destination(selected)
        }
        return createName.map { .create(name: $0) }
    }

    /// The footer's word for Enter: "move here", "add", "remove" (the
    /// highlighted label is one every conversation has) or "create".
    public var enterHint: String {
        switch choice {
        case .create:
            return "create"
        case .destination(let destination):
            switch purpose {
            case .move:
                return "move here"
            case .label:
                return checked.contains(destination.mailboxID) ? "remove" : "add"
            }
        case nil:
            switch purpose {
            case .move:
                return "move here"
            case .label:
                return "add"
            }
        }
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

    /// Drop destinations that went away while the picker was open, keeping
    /// the highlight on the same row when it stays (else on the first).
    ///
    /// - Parameter ids: The mailboxes that went.
    public func removeDestinations(_ ids: Set<Int64>) {
        let highlightedID: Int64? = selected?.mailboxID
        let kept: [MoveDestination] = destinations.filter { !ids.contains($0.mailboxID) }
        guard kept.count != destinations.count else {
            return
        }
        destinations = kept
        highlighted = highlightedID.flatMap { id in results.firstIndex { $0.mailboxID == id } } ?? 0
    }

    /// Highlight a row (the pointer is over it).
    ///
    /// - Parameter index: Its position in `results`.
    public func highlight(_ index: Int) {
        highlighted = index
    }
}
