import Foundation
import RimuCore

/// A text link of an "Outgoing message" row.
public enum OutgoingRowLink: Equatable, Sendable, CaseIterable {
    /// Take the send back within its undo window (the undo bar's Undo).
    case undo
    /// Try again now (the Outbox's Retry).
    case retry
    /// Select the message in the Outbox.
    case openInOutbox

    /// The link's text.
    public var title: String {
        switch self {
        case .undo:
            return "Undo"
        case .retry:
            return "Retry"
        case .openInOutbox:
            return "Open in Outbox"
        }
    }
}

/// Where a reply or forward waiting in its conversation stands, for its
/// "Outgoing message" row (Figma 211:299, Status variants).
public enum OutgoingRowStatus: Equatable, Sendable {
    /// Queued and still inside the undo-send window: "Sending in N s".
    case undoWindow(secondsLeft: Int)
    /// Held until a time the user chose ("Send Later"), Unix seconds.
    case scheduled(until: Int64)
    /// Queued past the window while online (due, or its account's pass running): "Sending…".
    case sending
    /// Queued while the app is offline: "Waiting for connection".
    case waiting
    /// Refused, or its last attempt failed and no retry was asked for: "Not sent".
    case failed

    /// The row's status for an entry, from the Outbox's own phase (so the
    /// Outbox and the thread always agree) and the undo window.
    ///
    /// A queued entry whose `notBefore` is still ahead is in its undo
    /// window, whatever else holds. Otherwise the Outbox phase decides:
    /// sending and queued read "Sending…", waiting reads "Waiting for
    /// connection", failed (core state failed, or queued after a failed
    /// attempt) reads "Not sent".
    ///
    /// - Parameters:
    ///   - entry: The outbox entry.
    ///   - phase: Its Outbox phase (`OutboxPresentation.phase`, or a snapshot's).
    ///   - now: The current time (Unix seconds, with fractions).
    /// - Returns: The status.
    public static func of(_ entry: OutboxEntry, phase: OutboxPhase, now: TimeInterval) -> OutgoingRowStatus {
        switch entry.status {
        case .queued:
            let left: TimeInterval = TimeInterval(entry.notBefore) - now
            if left > 0 && entry.scheduled {
                return .scheduled(until: entry.notBefore)
            }
            if left > 0 {
                return .undoWindow(secondsLeft: Int(left.rounded(.up)))
            }
        case .sending, .sent, .failed:
            break
        }
        switch phase {
        case .sending, .queued, .scheduled:
            return .sending
        case .waiting:
            return .waiting
        case .failed, .unsigned, .unencrypted:
            return .failed
        }
    }

    /// The row's status for an entry from the app's state, through `OutboxPresentation.phase`.
    ///
    /// - Parameters:
    ///   - entry: The outbox entry.
    ///   - now: The current time (Unix seconds, with fractions).
    ///   - offline: Whether the app is offline.
    ///   - passRunning: Whether a delivery pass of its account is running.
    /// - Returns: The status.
    public static func of(_ entry: OutboxEntry, now: TimeInterval, offline: Bool, passRunning: Bool) -> OutgoingRowStatus {
        let phase: OutboxPhase = OutboxPresentation.phase(
            entry, now: Int64(now.rounded(.down)), offline: offline, passRunning: passRunning, host: nil)
        return of(entry, phase: phase, now: now)
    }

    /// The status text ("Sending in 5 s", "Sending…", "Waiting for connection", "Not sent").
    public var text: String {
        switch self {
        case .undoWindow(let secondsLeft):
            return "Sending in \(secondsLeft) s"
        case .scheduled(let until):
            return "Sends \(LaterTimes.label(Date(timeIntervalSince1970: TimeInterval(until))))"
        case .sending:
            return "Sending…"
        case .waiting:
            return "Waiting for connection"
        case .failed:
            return "Not sent"
        }
    }

    /// The 14 pt status icon: clock, cloud-off or alert.
    public var icon: Icon {
        switch self {
        case .undoWindow, .sending, .scheduled:
            return .clock
        case .waiting:
            return .cloudOff
        case .failed:
            return .alert
        }
    }

    /// The colour of the icon and text: text/accent, status/warning or status/danger.
    public var tone: OutboxTone {
        switch self {
        case .undoWindow, .sending:
            return .accent
        case .scheduled:
            return .secondary
        case .waiting:
            return .warning
        case .failed:
            return .danger
        }
    }

    /// The links after the status, in order.
    public var links: [OutgoingRowLink] {
        switch self {
        case .undoWindow:
            return [.undo]
        case .sending, .waiting, .scheduled:
            return []
        case .failed:
            return [.retry, .openInOutbox]
        }
    }

    /// Whether the status changes with time alone (the countdown).
    public var counts: Bool {
        switch self {
        case .undoWindow:
            return true
        case .sending, .waiting, .failed, .scheduled:
            return false
        }
    }
}
