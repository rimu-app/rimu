import Foundation

/// Development aid for photographing the invitation card (Figma "33 ·
/// Calendar invites") on the open message, in memory only: nothing is
/// asked of the core, sent or opened. `RIMU_SNAPSHOT_INVITE=` takes
///
/// - `request`: an unanswered invitation (Q1 roadmap review);
/// - `repeating`: an unanswered repeating one with many guests (Weekly sync);
/// - `allday`: an unanswered all-day one over two days (Team offsite);
/// - `answered`, `change-menu`: Q1 roadmap review accepted, the second
///   with its "Change" menu open;
/// - `updated`: Q1 roadmap review moved after it was accepted;
/// - `cancelled`: Q1 roadmap review cancelled by its organizer;
/// - `readonly`: Q1 roadmap review with nothing to answer;
/// - `toast-accepted`, `toast-maybe`, `toast-declined`: the answered card
///   with the bar after that answer (use `RIMU_SNAPSHOT_SETTLE=1`; the
///   bar's Undo is not meant to be used).
///
/// Open a message first (`RIMU_SNAPSHOT_KEYS=j`).
@MainActor
enum InviteSnapshotSample {
    /// The frames' organizer.
    private static let organizer: String = "Anna Petrova"

    /// Show the state the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let name = environment["RIMU_SNAPSHOT_INVITE"], let messageID = model.reader.state.row?.id else {
            return
        }
        let toast: InviteAnswer?
        let card: InviteCard?
        switch name {
        case "request":
            (card, toast) = (roadmap(.unanswered), nil)
        case "repeating":
            (card, toast) = (weeklySync(), nil)
        case "allday":
            (card, toast) = (offsite(), nil)
        case "answered", "change-menu":
            (card, toast) = (roadmap(.answered(.accepted)), nil)
        case "updated":
            (card, toast) = (roadmap(.updated(.accepted)), nil)
        case "cancelled":
            (card, toast) = (roadmap(.cancelled), nil)
        case "readonly":
            (card, toast) = (roadmap(.readOnly), nil)
        case "toast-accepted":
            (card, toast) = (roadmap(.answered(.accepted)), .accepted)
        case "toast-maybe":
            (card, toast) = (roadmap(.answered(.maybe)), .maybe)
        case "toast-declined":
            (card, toast) = (roadmap(.answered(.declined)), .declined)
        default:
            // An unknown value: no card.
            (card, toast) = (nil, nil)
        }
        guard let card else {
            return
        }
        model.invites.cards[messageID] = card
        if name == "change-menu" {
            model.reader.toggleInviteMenu(for: messageID)
        }
        if let toast {
            model.undo.present(
                UndoOffer(
                    kind: .inviteAnswer(outboxID: 0, messageID: messageID, previous: nil),
                    label: InviteText.toast(toast, organizer: organizer)))
        }
    }

    /// Q1 roadmap review, Wed 2 Dec 2026 14:00–15:00 in the Mac's time zone.
    ///
    /// - Parameter state: What the card offers.
    /// - Returns: The card.
    private static func roadmap(_ state: InviteState) -> InviteCard {
        InviteCard(
            title: "Q1 roadmap review", start: local(2026, 12, 2, 14, 0), end: local(2026, 12, 2, 15, 0),
            location: "Room Kauri", organizerName: organizer, guestNames: ["Tomás Ruiz", "Mira Chen"], youAreGuest: true,
            state: state)
    }

    /// Weekly sync, Mon 7 Dec 2026 10:00–10:30, weekly, eleven other guests.
    ///
    /// - Returns: The card.
    private static func weeklySync() -> InviteCard {
        let others: [String] = [
            "Tomás Ruiz", "Mira Chen", "Leilani Kahale", "Jonas Berg", "Priya Nair", "Sam Okafor", "Elena Rossi",
            "Hemi Walker", "Yuki Tanaka", "Marta Silva",
        ]
        return InviteCard(
            title: "Weekly sync", start: local(2026, 12, 7, 10, 0), end: local(2026, 12, 7, 10, 30),
            repeatLine: "Repeats weekly on Monday", location: "Video call, link in the message", organizerName: organizer,
            guestNames: others, youAreGuest: true, state: .unanswered)
    }

    /// Team offsite, Thu 10 – Fri 11 Dec 2026, all day.
    ///
    /// - Returns: The card.
    private static func offsite() -> InviteCard {
        InviteCard(
            title: "Team offsite", start: .allDay(year: 2026, month: 12, day: 10), end: .allDay(year: 2026, month: 12, day: 11),
            location: "Wellington", organizerName: "Olga Ivanova", guestNames: [], youAreGuest: true, state: .unanswered)
    }

    /// A moment at a wall-clock time in the Mac's time zone.
    ///
    /// - Parameters:
    ///   - year: The year.
    ///   - month: The month.
    ///   - day: The day.
    ///   - hour: The hour.
    ///   - minute: The minute.
    /// - Returns: The moment.
    private static func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> InviteTime {
        let parts: DateComponents = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return .instant(Calendar.current.date(from: parts) ?? Date(), tzid: TimeZone.current.identifier)
    }
}
