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
    /// The cursor goes to a row that is still to be read.
    case cursor
    /// Undo puts something back, and the cursor on it.
    case undone
    /// Stars or read marks; the rows and the cursor stay.
    case flags
}

/// What a command under way or waiting is still to do to the history of
/// what can be undone: Undo given after it is about what that leaves.
enum HistoryEffect {
    /// Nothing, or it is done.
    case none
    /// It adds what it does.
    case adds
    /// It takes the newest action, and has not yet (an Undo).
    case takes

    /// The effect of something that begins with a known change.
    ///
    /// - Parameter change: What it changes.
    init(of change: TargetChange) {
        switch change {
        case .rows, .flags:
            self = .adds
        case .selection, .list, .place, .cursor, .undone:
            self = .none
        }
    }
}

/// One command's place in the order: it changes what later ones act on, or
/// it waits for such a command.
@MainActor
final class CommandTurn {
    /// What it changes; `nil` while it waits, and for one that changes nothing.
    fileprivate(set) var change: TargetChange?
    /// When it was given.
    let given: ContinuousClock.Instant = .now
    /// What it is still to do to the undo history.
    var historyEffect: HistoryEffect
    /// Where it was given, or what it changes is.
    fileprivate(set) var place: WindowPlace = WindowPlace(tab: nil)
    /// The messages it changes; `nil` when that is not known.
    fileprivate(set) var messages: Set<UInt64>?
    /// Whether another tab was chosen since. Nobody there is dropped when it
    /// fails, and it goes on where it was given.
    fileprivate(set) var isLeft: Bool = false
    /// `UserChoices.all` when it began: what was chosen after that stays in front.
    var choice: Int?
    /// The order it is in.
    private let order: CommandOrder
    /// The turns an Undo came after without waiting in line (`afterOthers`).
    fileprivate var before: [CommandTurn] = []
    /// The turn of the same command in another window's order; it ends with this one.
    private var twin: CommandTurn?
    /// Whether it has ended.
    private var isOver: Bool = false
    /// Who waits for its end.
    private var followers: [CheckedContinuation<Void, Never>] = []
    /// How its command begins, while it waits for that.
    private var beginning: Beginning?
    /// What is done all the same when it is dropped before it begins.
    private var remainder: (@MainActor () -> Task<Void, Never>)?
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
    ///   - historyEffect: What it is to do to the undo history.
    ///   - beginning: How it begins, when it waits.
    ///   - remainder: What is done when it is dropped; `nil` for nothing.
    fileprivate init(
        in order: CommandOrder, change: TargetChange? = nil, historyEffect: HistoryEffect, beginning: Beginning? = nil,
        remainder: (@MainActor () -> Task<Void, Never>)? = nil
    ) {
        self.order = order
        self.change = change
        self.historyEffect = historyEffect
        self.beginning = beginning
        self.remainder = remainder
    }

    /// Whether later commands wait for this one. Not once it has ended, or
    /// the user went on to something else before it did.
    var isRunning: Bool {
        order.running === self
    }

    /// Whether it is still wanted: not once a row was clicked, or something
    /// else begun, where it was given.
    var goesOn: Bool {
        isRunning || isLeft
    }

    /// Whether the next command at a place depends on what this one changes.
    ///
    /// - Parameters:
    ///   - chosen: The place.
    ///   - shown: The messages a command there can be about.
    /// - Returns: `false` when neither has to do with the other.
    fileprivate func concerns(_ chosen: WindowPlace, showing shown: Set<UInt64>) -> Bool {
        guard !place.isSame(as: chosen) else {
            // Undo of a send changes nothing that is chosen in the list.
            return !(change == .undone && messages?.isEmpty == true)
        }
        switch change {
        case .rows, .place, .undone, .flags:
            return messages.map { !$0.isDisjoint(with: shown) } ?? true
        case .selection, .list, .cursor, nil:
            return false
        }
    }

    /// Whether Undo may be about what it does, and so comes after it.
    var isUndoable: Bool {
        switch change {
        case .rows, .undone, .flags, nil:
            return true
        case .selection, .list, .place, .cursor:
            return false
        }
    }

    /// What the command changes is changed: the next one can begin, also
    /// when this one still has something to load.
    func arrive() {
        order.end(self, arrived: true)
    }

    /// Let the command hold back those of another window too.
    ///
    /// - Parameter turn: Its turn in that window's order.
    func pair(with turn: CommandTurn) {
        twin = turn
    }

    /// Wait for what Undo came after: mail still being moved or marked, or
    /// another mailbox, which would change the list and the cursor under it.
    func afterOthers() async {
        for turn in before {
            switch turn.change {
            case .rows, .undone, .flags, .list, .place:
                await turn.ended()
            case .selection, .cursor, nil:
                // They change no mail, and end by themselves.
                break
            }
        }
        before = []
        await twin?.afterOthers()
    }

    /// Wait until it has ended, also when the later commands do not wait for it any more.
    func ended() async {
        if !isOver {
            await withCheckedContinuation { followers.append($0) }
        }
    }

    /// Note that it has ended.
    ///
    /// - Parameter arrived: Whether it did what the user was going for.
    fileprivate func end(arrived: Bool) {
        isOver = true
        let waiting: [CheckedContinuation<Void, Never>] = followers
        followers = []
        for follower in waiting {
            follower.resume()
        }
        if let twin {
            twin.order.end(twin, arrived: arrived)
        }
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

    /// Drop the command: it does nothing more than what it cannot leave undone.
    fileprivate func drop() {
        decide(Scope.$current.withValue(nil) { remainder?() })
    }

    /// Note what became of the command, for `finished`.
    ///
    /// - Parameter task: Its task; `nil` when it is dropped.
    private func decide(_ task: Task<Void, Never>?) {
        self.task = task
        beginning = nil
        remainder = nil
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
    /// The commands nobody waits for any more, but Undo: a row was clicked,
    /// or something else begun, before they were over.
    private var passed: [CommandTurn] = []

    /// Whether commands wait.
    var hasWaiting: Bool {
        !waiting.isEmpty
    }

    /// The commands under way and waiting, in the order given.
    var turns: [CommandTurn] {
        passed + (running.map { [$0] } ?? []) + waiting
    }

    /// Go on without waiting for the command under way.
    private func passRunning() {
        if let running {
            passed.append(running)
        }
        running = nil
    }

    /// A command begins that does not depend on the one under way, but
    /// changes what the next one acts on: that waits for this one alone.
    ///
    /// - Parameter change: What it changes.
    /// - Returns: Its turn.
    func begin(_ change: TargetChange) -> CommandTurn {
        dropWaiting()
        let turn: CommandTurn = CommandTurn(in: self, change: change, historyEffect: HistoryEffect(of: change))
        passRunning()
        if change == .list {
            giveUpSteps()
        }
        if change == .undone {
            turn.before = passed
        }
        running = turn
        return turn
    }

    /// Put a command after those given before it. It begins in the same
    /// step in which the one before it arrives.
    ///
    /// - Parameters:
    ///   - historyEffect: What it is to do to the undo history.
    ///   - remainder: What is done when it is dropped, for a command that
    ///     did a part at once; `nil` for nothing.
    ///   - beginning: How it begins; it ends the turn.
    /// - Returns: Its turn, to wait for (`CommandTurn.finished`).
    func enqueue(
        historyEffect: HistoryEffect, remainder: (@MainActor () -> Task<Void, Never>)? = nil,
        _ beginning: @escaping CommandTurn.Beginning
    ) -> CommandTurn {
        let turn: CommandTurn = CommandTurn(
            in: self, historyEffect: historyEffect, beginning: beginning, remainder: remainder)
        waiting.append(turn)
        return turn
    }

    /// A command that waited begins and changes something.
    ///
    /// - Parameters:
    ///   - turn: Its turn.
    ///   - change: What it changes.
    ///   - place: Where.
    ///   - messages: The messages it changes; `nil` when that is not known.
    func note(_ turn: CommandTurn, changes change: TargetChange, at place: WindowPlace, messages: Set<UInt64>?) {
        turn.change = change
        turn.messages = messages
        switch change {
        case .rows, .place, .cursor, .flags:
            turn.place = place
        case .selection, .list, .undone:
            // The list's, whichever tab is in front.
            turn.place = WindowPlace(tab: nil)
        }
    }

    /// A command is over for those after it. Only the one they wait for counts.
    ///
    /// - Parameters:
    ///   - turn: Its turn.
    ///   - arrived: Whether it did what the user was going for.
    func end(_ turn: CommandTurn, arrived: Bool) {
        turn.end(arrived: arrived)
        passed.removeAll { $0 === turn }
        guard running === turn else {
            return
        }
        running = nil
        guard arrived || turn.isLeft else {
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

    /// Another place came in front because the user chose it, or the one in
    /// front was chosen again. What waits is dropped. The command under way
    /// goes on where it was given, and holds back what is given here only
    /// when it is about the same mail; back at its own place it does again.
    ///
    /// - Parameters:
    ///   - place: The place.
    ///   - shown: The messages a command there can be about.
    func chose(_ place: WindowPlace, showing shown: Set<UInt64>) {
        dropWaiting()
        if let running {
            running.isLeft = !running.place.isSame(as: place)
            if !running.concerns(place, showing: shown) {
                passRunning()
            }
        }
        if running == nil, let index = passed.lastIndex(where: { $0.isLeft && $0.concerns(place, showing: shown) }) {
            let turn: CommandTurn = passed.remove(at: index)
            turn.isLeft = !turn.place.isSame(as: place)
            running = turn
        }
    }

    /// Give up what was left in the list and still goes on to a row or a
    /// selection there: something else was chosen in it.
    private func giveUpSteps() {
        for turn in passed {
            switch turn.change {
            case .cursor, .selection:
                turn.isLeft = turn.isLeft && turn.place.tab != nil
            case .rows, .list, .place, .undone, .flags, nil:
                break
            }
        }
    }

    /// A row was clicked, which names what comes next. What waits is
    /// dropped; what is given from now on is about that row and does not
    /// wait for rows that leave, for Undo, which leaves the cursor there, for
    /// a tab still to open, which stays behind the list, or
    /// for Select All and a step to a row still to be read, which are given up. It
    /// still waits when the row is one of those leaving, or the list changes.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - keepsSelection: Whether the click adds to the selection, which
    ///     can hold a row that is leaving.
    func rowClicked(_ row: UInt64, keepsSelection: Bool) {
        dropWaiting()
        giveUpSteps()
        switch running?.change {
        case .rows(let leaving):
            if !keepsSelection, !leaving.contains(row) {
                passRunning()
            }
        case .selection, .cursor, .undone, .place:
            // A tab still to come stays behind the row (`UserChoices`).
            passRunning()
        case .list, .flags, nil:
            break
        }
    }
}
