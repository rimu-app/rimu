import Foundation

/// What the reader's invitation card shows for a message that carries a
/// calendar invitation (Figma "33 · Calendar invites"). The core reads the
/// invitation and decides every field; the app only lays it out.
public struct InviteCard: Equatable, Sendable {
    /// The event's title, as written (empty when the event has none).
    public var title: String
    /// When it starts.
    public var start: InviteTime
    /// When it ends: for an all-day event the last day it covers
    /// (inclusive); `nil` for a timed event without an end.
    public var end: InviteTime?
    /// How it repeats, in words ("Repeats weekly on Monday"), if it does.
    public var repeatLine: String?
    /// Where, if given.
    public var location: String?
    /// The organizer's name (or address), if known.
    public var organizerName: String?
    /// The other guests' names, without the organizer and without the user, in the invitation's order.
    public var guestNames: [String]
    /// Whether the user is among the guests.
    public var youAreGuest: Bool
    /// What the card offers.
    public var state: InviteState

    /// Create a card.
    ///
    /// - Parameters:
    ///   - title: The event's title.
    ///   - start: When it starts.
    ///   - end: When it ends, if known.
    ///   - repeatLine: How it repeats, in words.
    ///   - location: Where.
    ///   - organizerName: The organizer's name.
    ///   - guestNames: The other guests, without the organizer and the user.
    ///   - youAreGuest: Whether the user is invited.
    ///   - state: What the card offers.
    public init(
        title: String, start: InviteTime, end: InviteTime?, repeatLine: String? = nil, location: String? = nil,
        organizerName: String? = nil, guestNames: [String] = [], youAreGuest: Bool = false, state: InviteState
    ) {
        self.title = title
        self.start = start
        self.end = end
        self.repeatLine = repeatLine
        self.location = location
        self.organizerName = organizerName
        self.guestNames = guestNames
        self.youAreGuest = youAreGuest
        self.state = state
    }
}

/// A time of an event.
public enum InviteTime: Equatable, Sendable {
    /// A fixed moment, shown in the Mac's time zone; `tzid` is the zone the
    /// organizer wrote it in, when known.
    case instant(Date, tzid: String?)
    /// A wall-clock time without a zone, shown as written.
    case floating(year: Int, month: Int, day: Int, hour: Int, minute: Int)
    /// A whole day.
    case allDay(year: Int, month: Int, day: Int)
}

/// What the card offers.
public enum InviteState: Equatable, Sendable {
    /// The event was cancelled: a first line, no actions.
    case cancelled
    /// Nothing to answer (the user is not asked, or it is not a request): "Add to Calendar" only.
    case readOnly
    /// Not answered yet: Accept, Maybe, Decline.
    case unanswered
    /// Answered: the answer, "Change".
    case answered(InviteAnswer)
    /// The event changed after it was answered: a first line with the earlier answer, and the three buttons again.
    case updated(InviteAnswer)
}

/// An answer to an invitation.
public enum InviteAnswer: CaseIterable, Equatable, Sendable {
    /// Will attend.
    case accepted
    /// Might attend.
    case maybe
    /// Will not attend.
    case declined
}

/// An answer the core had stored before a new one replaced it.
public struct StoredInviteAnswer: Equatable, Sendable {
    /// The event version (`SEQUENCE`) it answered.
    public var sequence: UInt32
    /// The answer.
    public var answer: InviteAnswer
    /// When it was given (Unix seconds).
    public var answeredAt: Int64

    /// Create a stored answer.
    ///
    /// - Parameters:
    ///   - sequence: The event version it answered.
    ///   - answer: The answer.
    ///   - answeredAt: When it was given (Unix seconds).
    public init(sequence: UInt32, answer: InviteAnswer, answeredAt: Int64) {
        self.sequence = sequence
        self.answer = answer
        self.answeredAt = answeredAt
    }
}

/// What answering an invitation queued.
public struct InviteReply: Equatable, Sendable {
    /// The queued reply in the Outbox, for `cancelSend`.
    public var outboxID: Int64
    /// The organizer the reply goes to, for the bar.
    public var organizerName: String
    /// The answer stored before this one, which Undo puts back (`nil`: none).
    public var previous: StoredInviteAnswer?

    /// Create a reply.
    ///
    /// - Parameters:
    ///   - outboxID: The queued reply.
    ///   - organizerName: The organizer it goes to.
    ///   - previous: The answer stored before.
    public init(outboxID: Int64, organizerName: String, previous: StoredInviteAnswer?) {
        self.outboxID = outboxID
        self.organizerName = organizerName
        self.previous = previous
    }
}
