import Foundation
import Observation
import RimuCore

/// The open Move or Label picker: what is being moved (conversations, or a
/// folder of the sidebar) or labelled, the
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
        /// Move this folder into the one chosen, or to the top level (the sidebar's "Move…").
        case folder(MovableFolder)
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
    /// The conversations to move or label, in list order; none when a folder is moved.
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
                reveal(0)
            }
        }
    }
    /// The highlighted row in `results`.
    public private(set) var highlighted: Int = 0
    /// Counts the times the list is to show the highlighted row: whenever
    /// anything but the pointer sets the highlight, also to the row it is on,
    /// which may be scrolled out of sight.
    private(set) var reveals: Int = 0

    /// Open the picker.
    ///
    /// - Parameters:
    ///   - purpose: Move, label or move a folder.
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

    /// "Move N conversations to…", "Label N conversations…" or "Move “Acme” into…".
    public var prompt: String {
        switch purpose {
        case .move:
            return MovePicker.prompt(count: rows.count)
        case .label:
            return MovePicker.labelPrompt(count: rows.count)
        case .folder(let folder):
            return MovePicker.folderPrompt(folder.name)
        }
    }

    /// The folder being moved, if the picker is for one.
    var folder: MovableFolder? {
        switch purpose {
        case .move, .label:
            return nil
        case .folder(let folder):
            return folder
        }
    }

    /// Whether every conversation has the label of a row.
    ///
    /// - Parameter destination: The row.
    /// - Returns: Whether its check shows.
    func isChecked(_ destination: MoveDestination) -> Bool {
        destination.mailboxID.map(checked.contains) ?? false
    }

    /// The destinations matching the filter.
    public var results: [MoveDestination] {
        MovePicker.filter(destinations, query: query)
    }

    /// The name offered as "Create “name”": the typed text when nothing
    /// matches; never when a folder is moved.
    public var createName: String? {
        switch purpose {
        case .move, .label:
            return MovePicker.nameToCreate(query: query, matches: results.count)
        case .folder:
            return nil
        }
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
            case .move, .folder:
                return "move here"
            case .label:
                return isChecked(destination) ? "remove" : "add"
            }
        case nil:
            switch purpose {
            case .move, .folder:
                return "move here"
            case .label:
                return "add"
            }
        }
    }

    /// The footer's word for the arrows: "move" the highlight, or "choose" when Enter moves a folder.
    var arrowsHint: String {
        switch purpose {
        case .move, .label:
            return "move"
        case .folder:
            return "choose"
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
        reveal(min(max(highlighted + delta, 0), count - 1))
    }

    /// Drop destinations that went away while the picker was open, keeping
    /// the highlight on the same row when it stays (else on the first). The
    /// list stays where it is when that row did not change.
    ///
    /// - Parameter ids: The mailboxes that went.
    public func removeDestinations(_ ids: Set<Int64>) {
        let chosen: MoveDestination? = selected
        let kept: [MoveDestination] = destinations.filter { !($0.mailboxID.map(ids.contains) ?? false) }
        guard kept.count != destinations.count else {
            return
        }
        destinations = kept
        let index: Int = chosen.flatMap { chosen in results.firstIndex { $0.id == chosen.id } } ?? 0
        if index != highlighted || selected?.id != chosen?.id {
            reveal(index)
        }
    }

    /// Highlight a row (the pointer is over it). The list does not scroll to it.
    ///
    /// - Parameter index: Its position in `results`.
    public func highlight(_ index: Int) {
        highlighted = index
    }

    /// Highlight a row and have the list show it.
    ///
    /// - Parameter index: Its position in `results`.
    private func reveal(_ index: Int) {
        highlighted = index
        reveals += 1
    }
}
