import Foundation

/// What a command under way changes for the ones after it.
enum TargetChange: Equatable {
    /// These list rows leave, and the cursor moves on.
    case rows(Set<UInt64>)
    /// Every row of the list is selected.
    case selection
    /// The list shows something else.
    case list
    /// Another tab comes in front, or a row opens.
    case place
}

/// One command's place in the order: it changes what later ones act on, or
/// it waits for such a command.
@MainActor
final class CommandTurn {
    /// What it changes; `nil` while it waits, and for one that changes nothing.
    fileprivate(set) var change: TargetChange?
    /// The order it is in.
    private let order: CommandOrder
    /// Whether it may begin, once that is known.
    private var verdict: Bool?
    /// Who waits to be told.
    private var waiter: CheckedContinuation<Bool, Never>?

    /// Create a turn.
    ///
    /// - Parameters:
    ///   - order: The order it is in.
    ///   - change: What it changes, when it begins at once.
    fileprivate init(in order: CommandOrder, change: TargetChange? = nil) {
        self.order = order
        self.change = change
    }

    /// Whether later commands wait for this one. Not once it has ended, or
    /// the user went on to something else before it did.
    var isRunning: Bool {
        order.running === self
    }

    /// What the command changes is changed: the next one can begin, also
    /// when this one still has something to load.
    func arrive() {
        order.end(self, arrived: true)
    }

    /// Wait until the commands before it have arrived.
    ///
    /// - Returns: Whether it may begin; `false` when one of them did not arrive.
    func reached() async -> Bool {
        if let verdict {
            return verdict
        }
        return await withCheckedContinuation { waiter = $0 }
    }

    /// Tell the command whether it may begin.
    ///
    /// - Parameter begins: Whether it may.
    fileprivate func decide(_ begins: Bool) {
        verdict = begins
        waiter?.resume(returning: begins)
        waiter = nil
    }

    /// The turn whose command the current task carries out.
    enum Scope {
        /// The turn, also when it is over.
        @TaskLocal static var current: CommandTurn?
    }
}

/// The commands given in one window, while one is under way that changes
/// what the next acts on: the later ones wait for it and take their target
/// only then, in the order given. When it fails, or does not end where the
/// user was going, those that wait are dropped: they were meant for
/// something that is not there. With nothing under way nobody waits.
@MainActor
final class CommandOrder {
    /// The command the next one waits for.
    private(set) var running: CommandTurn?
    /// The commands that wait, in the order given.
    private var waiting: [CommandTurn] = []

    /// Whether commands wait.
    var hasWaiting: Bool {
        !waiting.isEmpty
    }

    /// A command begins that does not depend on the one under way, but
    /// changes what the next one acts on: that waits for this one alone.
    ///
    /// - Parameter change: What it changes.
    /// - Returns: Its turn.
    func begin(_ change: TargetChange) -> CommandTurn {
        dropWaiting()
        let turn: CommandTurn = CommandTurn(in: self, change: change)
        running = turn
        return turn
    }

    /// Put a command after those given before it.
    ///
    /// - Returns: Its turn, to wait for (`CommandTurn.reached`).
    func enqueue() -> CommandTurn {
        let turn: CommandTurn = CommandTurn(in: self)
        waiting.append(turn)
        return turn
    }

    /// A command that waited begins and changes something.
    ///
    /// - Parameters:
    ///   - turn: Its turn.
    ///   - change: What it changes.
    func note(_ turn: CommandTurn, changes change: TargetChange) {
        turn.change = change
    }

    /// A command is over for those after it. Only the one they wait for counts.
    ///
    /// - Parameters:
    ///   - turn: Its turn.
    ///   - arrived: Whether it did what the user was going for.
    func end(_ turn: CommandTurn, arrived: Bool) {
        guard running === turn else {
            return
        }
        running = nil
        guard arrived else {
            dropWaiting()
            return
        }
        if !waiting.isEmpty {
            let next: CommandTurn = waiting.removeFirst()
            running = next
            next.decide(true)
        }
    }

    /// The user went somewhere else: what waits was meant for the place they left.
    func dropWaiting() {
        let dropped: [CommandTurn] = waiting
        waiting = []
        for turn in dropped {
            turn.decide(false)
        }
    }

    /// A row was clicked, which names what comes next. What waits is
    /// dropped; what is given from now on is about that row and does not
    /// wait for rows that leave or for Select All, which is given up. It
    /// still waits when the row is one of those leaving, or the list changes.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - keepsSelection: Whether the click adds to the selection, which
    ///     can hold a row that is leaving.
    func rowClicked(_ row: UInt64, keepsSelection: Bool) {
        dropWaiting()
        switch running?.change {
        case .rows(let leaving):
            if !keepsSelection, !leaving.contains(row) {
                running = nil
            }
        case .selection:
            running = nil
        case .list, .place, nil:
            break
        }
    }
}
