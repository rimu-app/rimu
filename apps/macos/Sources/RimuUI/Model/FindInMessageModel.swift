import Foundation
import Observation

/// A message body on screen whose words can be found: the message web view.
@MainActor
protocol FindableBody: AnyObject {
    /// Mark every match of some words, in place of those marked before.
    ///
    /// - Parameter query: The words.
    /// - Returns: How many matches there are.
    func markMatches(of query: String) async -> Int

    /// Make one match the current one.
    ///
    /// - Parameters:
    ///   - index: The match, counted from 0; `nil` leaves none current.
    ///   - reveals: Whether the pane scrolls to it.
    func showMatch(_ index: Int?, reveals: Bool) async

    /// Take every mark away.
    func endFind() async
}

/// Find in message: the bar over a reading pane, the words in it, and the
/// matches in the expanded messages of the conversation, counted through
/// from the first message to the last. One per reader.
///
/// The bodies announce themselves once they are loaded (`bodyIsReady`) and
/// when they go (`bodyIsGone`), so a message expanded while the bar is open
/// is searched too, and one that is collapsed is not counted any more.
@MainActor
@Observable
final class FindInMessageModel {
    /// One match: the message it is in and its number there, from 0.
    struct Match: Equatable {
        /// The message.
        let messageID: UInt64
        /// The match's number in that message.
        let index: Int
    }

    /// A body on screen, not kept alive.
    private struct Body {
        /// The body.
        weak var body: (any FindableBody)?
    }

    /// Whether the bar is shown.
    private(set) var isOpen: Bool = false
    /// The words in the field.
    private(set) var query: String = ""
    /// Bumped each time the field is to get the keyboard.
    private(set) var focusRequests: Int = 0
    /// The match the reader is at.
    private(set) var current: Match?
    /// How many matches each message has.
    private var counts: [UInt64: Int] = [:]
    /// Whether `counts` is about the words in the field.
    private var isCounted: Bool = false
    /// Whether the field has the keyboard, as AppKit reports it.
    @ObservationIgnored var isFieldFocused: Bool = false
    /// The messages that can be searched, in the order on screen.
    @ObservationIgnored var order: @MainActor () -> [UInt64] = { [] }
    /// The bodies on screen, by message.
    @ObservationIgnored private var bodies: [UInt64: Body] = [:]
    /// Counts the searches: one that another replaced changes nothing.
    @ObservationIgnored private var generation: Int = 0
    /// The last piece of work on the bodies; each waits for the one before,
    /// so that marks are never put on after they were to go.
    @ObservationIgnored private var work: Task<Void, Never>?

    /// Whether there is something to find.
    private var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The matches of the messages on screen, in order.
    private var shownCounts: [(id: UInt64, count: Int)] {
        order().compactMap { id in counts[id].map { (id, $0) } }
    }

    /// How many matches there are.
    var total: Int {
        shownCounts.reduce(0) { $0 + $1.count }
    }

    /// The current match's number among all, from 1; `nil` while there is none.
    var position: Int? {
        guard let current else {
            return nil
        }
        var before: Int = 0
        for (id, count) in shownCounts {
            if id == current.messageID {
                return before + current.index + 1
            }
            before += count
        }
        return nil
    }

    /// "1 of 2" or "No matches"; `nil` while nothing was typed or counted yet.
    var status: String? {
        guard hasQuery, isCounted else {
            return nil
        }
        guard total > 0 else {
            return "No matches"
        }
        return position.map { "\($0) of \(total)" }
    }

    /// Whether there is a match to go to.
    var canStep: Bool {
        hasQuery && isCounted && total > 0
    }

    // MARK: The bar

    /// Show the bar and give its field the keyboard. Words left from before
    /// are found again.
    func open() {
        if !isOpen {
            isOpen = true
            if hasQuery {
                search()
            }
        }
        focusRequests += 1
    }

    /// Close the bar and take the marks away. The words stay for the next time.
    func close() {
        guard isOpen else {
            return
        }
        isOpen = false
        isFieldFocused = false
        forgetMatches()
        let shown: [any FindableBody] = bodies.values.compactMap(\.body)
        enqueue {
            for body in shown {
                await body.endFind()
            }
        }
    }

    /// Close the bar and forget the words: another conversation is shown.
    func reset() {
        close()
        query = ""
    }

    /// Find other words, starting at the first match.
    ///
    /// - Parameter text: The field's text.
    func setQuery(_ text: String) {
        guard text != query else {
            return
        }
        query = text
        if isOpen {
            search()
        }
    }

    /// Go to the next or the previous match, around the ends.
    ///
    /// - Parameter delta: 1 for the next, -1 for the previous.
    func step(by delta: Int) async {
        // A key pressed right after the last letter waits for its search.
        await work?.value
        let shown: [(id: UInt64, count: Int)] = shownCounts
        let total: Int = self.total
        guard isOpen, canStep, let position else {
            return
        }
        var target: Int = (position - 1 + delta) % total
        target = target < 0 ? target + total : target
        for (id, count) in shown {
            if target < count {
                await move(to: Match(messageID: id, index: target), reveals: true)
                return
            }
            target -= count
        }
    }

    // MARK: The bodies

    /// Take a body that finished loading; it is searched when the bar is open.
    ///
    /// - Parameters:
    ///   - body: The body.
    ///   - messageID: Its message.
    func bodyIsReady(_ body: any FindableBody, for messageID: UInt64) {
        bodies[messageID] = Body(body: body)
        guard isOpen, hasQuery else {
            return
        }
        let generation: Int = self.generation
        let query: String = self.query
        enqueue { [self] in
            guard generation == self.generation else {
                return
            }
            let count: Int = await body.markMatches(of: query)
            guard generation == self.generation, bodies[messageID]?.body === body else {
                return
            }
            counts[messageID] = count
            isCounted = true
            if let current, current.messageID == messageID {
                // The same message was rendered again: its match may have gone.
                await settle(at: current.index < count ? current : nil, reveals: false)
            } else if current == nil {
                await settle(at: nil, reveals: true)
            }
        }
    }

    /// Let go of a body that is replaced or goes away.
    ///
    /// - Parameters:
    ///   - body: The body.
    ///   - messageID: Its message.
    func bodyIsGone(_ body: any FindableBody, for messageID: UInt64) {
        guard bodies[messageID]?.body === body else {
            return
        }
        bodies[messageID] = nil
        // Later: this runs while SwiftUI takes the view down, when what the bar shows must not change.
        Task {
            guard bodies[messageID] == nil, counts[messageID] != nil else {
                return
            }
            counts[messageID] = nil
            if current?.messageID == messageID {
                await settle(at: nil, reveals: false)
            }
        }
    }

    /// Wait until nothing is being searched or cleared. For tests and pictures.
    func finishedSearching() async {
        while let task = work {
            await task.value
            if work == task {
                work = nil
            }
        }
    }

    // MARK: Searching

    /// Do something with the bodies once everything asked for before is done.
    ///
    /// - Parameter step: What to do.
    private func enqueue(_ step: @escaping @MainActor () async -> Void) {
        let earlier: Task<Void, Never>? = work
        work = Task {
            await earlier?.value
            await step()
        }
    }

    /// Search every body for the words in the field, in place of a search under way.
    private func search() {
        guard hasQuery else {
            forgetMatches()
            let shown: [any FindableBody] = bodies.values.compactMap(\.body)
            enqueue {
                for body in shown {
                    await body.endFind()
                }
            }
            return
        }
        generation += 1
        let generation: Int = self.generation
        let query: String = self.query
        enqueue { [self] in
            var found: [UInt64: Int] = [:]
            for id in order() {
                // More was typed meanwhile: that search marks everything itself.
                guard generation == self.generation else {
                    return
                }
                guard let body = bodies[id]?.body else {
                    // Still loading: it announces itself.
                    continue
                }
                found[id] = await body.markMatches(of: query)
            }
            guard generation == self.generation else {
                return
            }
            counts = found
            isCounted = !found.isEmpty
            current = nil
            await settle(at: nil, reveals: true)
        }
    }

    /// Forget what was found, and any search under way.
    private func forgetMatches() {
        generation += 1
        counts = [:]
        isCounted = false
        current = nil
    }

    /// Stand at a match, or at the first one there is.
    ///
    /// - Parameters:
    ///   - match: The match to stay at; `nil` for the first.
    ///   - reveals: Whether the pane scrolls to it.
    private func settle(at match: Match?, reveals: Bool) async {
        let first: Match? = shownCounts.first { $0.count > 0 }.map { Match(messageID: $0.id, index: 0) }
        guard let target = match ?? first else {
            current = nil
            return
        }
        await move(to: target, reveals: reveals)
    }

    /// Make a match the current one, in its message and nowhere else.
    ///
    /// - Parameters:
    ///   - match: The match.
    ///   - reveals: Whether the pane scrolls to it.
    private func move(to match: Match, reveals: Bool) async {
        let previous: Match? = current
        current = match
        if let previous, previous.messageID != match.messageID {
            await bodies[previous.messageID]?.body?.showMatch(nil, reveals: false)
        }
        await bodies[match.messageID]?.body?.showMatch(match.index, reveals: reveals)
    }
}
