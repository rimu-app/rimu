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
    /// How its command begins, while it waits for that.
    private var beginning: Beginning?
    /// Whether it is decided what became of it.
    private var isDecided: Bool = false
    /// Its command's task; `nil` when it was dropped.
    private var task: Task<Void, Never>?
    /// Who waits for the decision.
    private var waiter: CheckedContinuation<Void, Never>?

    /// Begins a command: takes what it acts on, and returns the task that does the rest.
    typealias Beginning = @MainActor (CommandTurn) -> Task<Void, Never>

    /// Create a turn.
    ///
    /// - Parameters:
    ///   - order: The order it is in.
    ///   - change: What it changes, when it begins at once.
    ///   - beginning: How it begins, when it waits.
    fileprivate init(in order: CommandOrder, change: TargetChange? = nil, beginning: Beginning? = nil) {
        self.order = order
        self.change = change
        self.beginning = beginning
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

    /// Wait until a command that waited is done, or dropped because one before it did not arrive.
    func finished() async {
        if !isDecided {
            await withCheckedContinuation { waiter = $0 }
        }
        await task?.value
    }

    /// Begin the command, now: what it acts on is taken before anything
    /// else can happen, so there is no moment in which it neither waits,
    /// and could be dropped by a click, nor has its target.
    fileprivate func begin() {
        // Not within the turn of the command that ends here.
        decide(Scope.$current.withValue(nil) { beginning?(self) })
    }

    /// Drop the command: it does nothing.
    fileprivate func drop() {
        decide(nil)
    }

    /// Note what became of the command, for `finished`.
    ///
    /// - Parameter task: Its task; `nil` when it is dropped.
    private func decide(_ task: Task<Void, Never>?) {
        self.task = task
        beginning = nil
        isDecided = true
        waiter?.resume()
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

    /// Put a command after those given before it. It begins in the same
    /// step in which the one before it arrives.
    ///
    /// - Parameter beginning: How it begins; it ends the turn.
    /// - Returns: Its turn, to wait for (`CommandTurn.finished`).
    func enqueue(_ beginning: @escaping CommandTurn.Beginning) -> CommandTurn {
        let turn: CommandTurn = CommandTurn(in: self, beginning: beginning)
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
            next.begin()
        }
    }

    /// The user went somewhere else: what waits was meant for the place they left.
    func dropWaiting() {
        let dropped: [CommandTurn] = waiting
        waiting = []
        for turn in dropped {
            turn.drop()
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
