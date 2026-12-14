import Foundation
import RimuCore

/// Converts the core's invitation types to the app's and back.
enum InviteBridge {
    /// The app's card for the core's.
    ///
    /// - Parameter card: The core's card.
    /// - Returns: The card the reader shows.
    static func card(_ card: RimuCore.InviteCard) -> InviteCard {
        InviteCard(
            title: card.title, start: time(card.start), end: card.end.map(time), repeatLine: card.`repeat`,
            location: card.location, organizerName: card.organizerName, guestNames: card.guestNames,
            youAreGuest: card.youAreGuest, state: state(card.state))
    }

    /// The app's time for the core's.
    ///
    /// - Parameter time: The core's time.
    /// - Returns: The same moment, day or wall-clock time.
    static func time(_ time: RimuCore.InviteTime) -> InviteTime {
        switch time {
        case .instant(let utcSeconds, let tzid):
            return .instant(Date(timeIntervalSince1970: TimeInterval(utcSeconds)), tzid: tzid)
        case .floating(let year, let month, let day, let hour, let minute):
            return .floating(year: Int(year), month: Int(month), day: Int(day), hour: Int(hour), minute: Int(minute))
        case .allDay(let year, let month, let day):
            return .allDay(year: Int(year), month: Int(month), day: Int(day))
        }
    }

    /// The app's card state for the core's.
    ///
    /// - Parameter state: The core's state.
    /// - Returns: The state.
    static func state(_ state: RimuCore.InviteState) -> InviteState {
        switch state {
        case .cancelled:
            return .cancelled
        case .readOnly:
            return .readOnly
        case .unanswered:
            return .unanswered
        case .answered(let answer):
            return .answered(self.answer(answer))
        case .updated(let previous):
            return .updated(self.answer(previous))
        }
    }

    /// The app's answer for the core's.
    ///
    /// - Parameter answer: The core's answer.
    /// - Returns: The answer.
    static func answer(_ answer: RimuCore.InviteAnswer) -> InviteAnswer {
        switch answer {
        case .accepted:
            return .accepted
        case .maybe:
            return .maybe
        case .declined:
            return .declined
        }
    }

    /// The core's answer for the app's.
    ///
    /// - Parameter answer: The app's answer.
    /// - Returns: The answer.
    static func coreAnswer(_ answer: InviteAnswer) -> RimuCore.InviteAnswer {
        switch answer {
        case .accepted:
            return .accepted
        case .maybe:
            return .maybe
        case .declined:
            return .declined
        }
    }

    /// The app's stored answer for the core's.
    ///
    /// - Parameter stored: The core's record.
    /// - Returns: The record.
    static func stored(_ stored: RimuCore.StoredInviteAnswer) -> StoredInviteAnswer {
        StoredInviteAnswer(sequence: stored.sequence, answer: answer(stored.answer), answeredAt: stored.answeredAt)
    }

    /// The core's stored answer for the app's.
    ///
    /// - Parameter stored: The app's record.
    /// - Returns: The record.
    static func coreStored(_ stored: StoredInviteAnswer) -> RimuCore.StoredInviteAnswer {
        RimuCore.StoredInviteAnswer(
            sequence: stored.sequence, answer: coreAnswer(stored.answer), answeredAt: stored.answeredAt)
    }
}
