import Foundation
import RimuCore

/// States of "Snooze" and "Send Later" for snapshot runs, shown without
/// snoozing, scheduling or sending anything:
/// `RIMU_SNAPSHOT_LATER=snooze-menu` (the open conversation's Snooze
/// menu), `snooze-pick` (its date and time popover), `snoozed-toast`,
/// `unsnoozed-toast`, `scheduled-toast` (the three bars),
/// `send-later-menu` and `send-later-pick` (a compose window with the
/// Send Later menu or its popover open), `outbox` (the Outbox with a
/// scheduled message opened), `snoozed-list` (the Snoozed mailbox) and
/// `snooze-return` (really snoozes the open conversation for ten seconds
/// and waits for its return: for a scratch data directory only). Times are those of the Figma frames'
/// example: Wednesday 08:00 of the coming week.
@MainActor
enum LaterSnapshotSample {
    /// How the Send Later button opens in the next compose window, for a snapshot run only.
    static var composeOpens: LaterPicker.Stage?

    /// The example time: the coming Wednesday, 08:00.
    ///
    /// - Parameter now: The current time.
    /// - Returns: The time.
    static func exampleTime(now: Date = Date()) -> Date {
        LaterTimes.coming(weekday: 4, at: 8, now: now, calendar: .current)
    }

    /// Show the state the environment names.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The app model, its window on screen.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_LATER"] else {
            return
        }
        let now: Date = Date()
        let time: Date = exampleTime(now: now)
        switch state {
        case "snooze-menu", "snooze-pick":
            guard let row = model.list.selectedRow else {
                return
            }
            model.snoozePicker = SnoozePickerState(rows: [row], place: .toolbar, now: now, opensAtPick: state == "snooze-pick")
        case "snoozed-toast":
            model.undo.present(
                UndoOffer(kind: .snooze(threadIDs: []), label: SnoozeText.snoozed(count: 1, until: time, now: now)))
        case "unsnoozed-toast":
            model.undo.present(UndoOffer(kind: .unsnooze([]), label: SnoozeText.unsnoozed(count: 1)))
        case "scheduled-toast":
            model.undo.present(
                UndoOffer(kind: .scheduledSend(outboxID: 0), label: "Scheduled for \(LaterTimes.label(time, now: now))"))
        case "send-later-menu", "send-later-pick":
            composeOpens = state == "send-later-pick" ? .pick : .menu
            FormattingSnapshotSample.openCompose(in: model)
            try? await Task.sleep(for: .seconds(1))
        case "outbox":
            await showOutbox(sendingAt: time, in: model)
        case "snoozed-list":
            await model.select(.smart(.snoozed))
        case "snooze-return":
            await snoozeAndWait(in: model, log: environment["RIMU_SNAPSHOT_DIR"])
        default:
            // Any other value: nothing to show.
            return
        }
    }

    /// Really snooze the open conversation for ten seconds in the data
    /// directory of this run, wait for the timer to bring it back, and
    /// write what the list and the sidebar showed at each step to
    /// `snooze-return.txt` (a check of the whole path on a scratch copy;
    /// nothing is sent and nothing changes on the server).
    ///
    /// - Parameters:
    ///   - model: The app model, a conversation open.
    ///   - log: The directory the notes go to, if any.
    private static func snoozeAndWait(in model: AppModel, log: String?) async {
        guard let row = model.list.selectedRow else {
            return
        }
        var lines: [String] = []
        /// Note the list's first rows and the Snoozed count.
        func note(_ step: String) {
            let rows: String = model.list.rows.prefix(3)
                .map { "\($0.threadId)\($0.returnedAt == nil ? "" : " returned")" }.joined(separator: ", ")
            let snoozed: UInt32 = model.sidebar.smart.first { $0.kind == .snoozed }?.total ?? 0
            let inbox: UInt32 = model.sidebar.smart.first { $0.kind == .allInboxes }?.total ?? 0
            lines.append("\(step): first rows [\(rows)], inbox \(inbox), snoozed \(snoozed), toast \(model.undo.offer?.label ?? "none")")
        }
        note("before (thread \(row.threadId))")
        await model.snooze([row], until: Date().addingTimeInterval(10))
        note("snoozed")
        try? await Task.sleep(for: .seconds(13))
        note("after 13 s")
        if let log {
            try? lines.joined(separator: "\n").write(toFile: log + "/snooze-return.txt", atomically: true, encoding: .utf8)
        }
    }

    /// Show the Outbox with one scheduled message, opened.
    ///
    /// - Parameters:
    ///   - time: When it is to be sent.
    ///   - model: The app model.
    private static func showOutbox(sendingAt time: Date, in model: AppModel) async {
        let account: Int64 = model.sidebar.accounts.first?.id ?? -1
        let anna: Person = Person(name: "Anna Petrova", email: "anna@example.com")
        let due: Int64 = Int64(time.timeIntervalSince1970)
        var entry: OutboxEntry = OutboxEntry(
            id: -1, accountId: account, fromAddress: "", subject: "Re: Invoice #2026-114 for November",
            recipients: [anna.email], status: .queued, error: nil, attempts: 0,
            queuedAt: Int64(Date().timeIntervalSince1970), notBefore: due, lastAttempt: nil)
        entry.scheduled = true
        let message: OutgoingMessage = OutgoingMessage(
            document: "<p>Hi Anna,</p><p>Thanks, the invoice looks right. Can you add the PO number?</p><p>Gleb</p>",
            to: [anna], cc: [], bcc: [], attachments: [])
        model.outbox.snapshot = (phases: [-1: .scheduled(until: due)], offline: false, messages: [-1: message])
        model.outbox.showForSnapshot(
            [entry], summaries: [-1: OutgoingSummary(people: [anna], bcc: [], attachments: [])], selected: -1)
        await model.select(.outbox)
    }
}
