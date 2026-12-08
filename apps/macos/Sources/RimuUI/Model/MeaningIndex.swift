import Foundation
import RimuCore

/// How far indexing for search by meaning has come.
public struct MeaningProgress: Equatable, Sendable {
    /// Messages that have their meaning indexed.
    public let done: UInt64
    /// Messages in the search index.
    public let total: UInt64
    /// Why the work waits, or `nil` while it runs.
    public let hold: PowerHold?

    /// Create a progress value.
    ///
    /// - Parameters:
    ///   - done: Messages indexed.
    ///   - total: Messages in all.
    ///   - hold: Why the work waits, if it does.
    public init(done: UInt64, total: UInt64, hold: PowerHold?) {
        self.done = done
        self.total = total
        self.hold = hold
    }

    /// The RUNNING card: no account, and the reason to wait in place of the done count.
    public var operation: ActivityOperation {
        ActivityOperation(accountID: nil, accountName: nil, task: .meaning, done: done, total: total, hold: hold?.text)
    }
}

/// How one round of the background indexer ended.
public enum MeaningRound: Equatable, Sendable {
    /// It indexed messages and more wait.
    case worked
    /// More wait, but it gave way to a search.
    case yielded
    /// Nothing waits.
    case idle
    /// Messages wait, and so does the work, for this reason.
    case held(PowerHold)
    /// The step failed (logged once).
    case failed
}

/// How long the indexer rests after each kind of round.
public struct MeaningPauses: Equatable, Sendable {
    /// After a step that indexed messages.
    public let worked: Duration
    /// After giving way to a search.
    public let yielded: Duration
    /// When nothing waits (new mail is looked for again after this).
    public let idle: Duration
    /// While on battery, in Low Power Mode or hot.
    public let held: Duration
    /// After a failure.
    public let failed: Duration

    /// The app's pauses: a breath between steps, a second for a search, a
    /// minute when idle, half a minute while held, ten minutes after a failure.
    public static let standard: MeaningPauses = MeaningPauses(
        worked: .milliseconds(100), yielded: .seconds(1), idle: .seconds(60), held: .seconds(30), failed: .seconds(600))

    /// Create the pauses.
    ///
    /// - Parameters:
    ///   - worked: After a step that indexed messages.
    ///   - yielded: After giving way to a search.
    ///   - idle: When nothing waits.
    ///   - held: While the work waits for power or heat.
    ///   - failed: After a failure.
    public init(worked: Duration, yielded: Duration, idle: Duration, held: Duration, failed: Duration) {
        self.worked = worked
        self.yielded = yielded
        self.idle = idle
        self.held = held
        self.failed = failed
    }

    /// The pause after a round.
    ///
    /// - Parameter round: How the round ended.
    /// - Returns: How long to rest before the next one.
    public func after(_ round: MeaningRound) -> Duration {
        switch round {
        case .worked:
            return worked
        case .yielded:
            return yielded
        case .idle:
            return idle
        case .held:
            return held
        case .failed:
            return failed
        }
    }
}

extension ActivityEvents {
    /// "Search by meaning is ready" · "235,104 messages" when a pass over a backlog is done. No account.
    ///
    /// - Parameters:
    ///   - messages: Messages the pass indexed.
    ///   - now: The time to log.
    ///   - locale: The locale for the count.
    /// - Returns: The entry.
    public static func meaningIndexed(messages: UInt64, now: Date, locale: Locale = .current) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: nil, accountName: nil, status: .done, text: "Search by meaning is ready",
            result: ActivityFormat.messages(messages, locale: locale), detail: nil)
    }

    /// "Couldn't prepare search by meaning" with the reason as details. No account.
    ///
    /// - Parameters:
    ///   - reason: The core's message.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func meaningFailed(reason: String, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: nil, accountName: nil, status: .error, text: "Couldn't prepare search by meaning", result: nil,
            detail: ActivityErrorDetail(host: nil, message: reason, fixable: false))
    }
}
