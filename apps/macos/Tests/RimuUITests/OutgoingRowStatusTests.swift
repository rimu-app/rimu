import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The status of an "Outgoing message" row (Figma 211:299): one pure
/// function over the outbox entry, the Outbox phase and the clock.
final class OutgoingRowStatusTests: XCTestCase {
    /// Unix seconds the tests call "now".
    private let now: Int64 = 1_796_033_040

    /// An entry queued at `now - 1` (due at `notBefore`).
    ///
    /// - Parameters:
    ///   - status: Its core state.
    ///   - error: The last failure.
    ///   - attempts: Failed attempts.
    ///   - notBefore: The end of its undo window.
    /// - Returns: The entry.
    private func entry(
        _ status: OutboxStatus = .queued, error: String? = nil, attempts: UInt32 = 0, notBefore: Int64? = nil
    ) -> OutboxEntry {
        OutboxEntry(
            id: 1, accountId: 1, fromAddress: "me@example.com", subject: "Re: Invoice", recipients: ["anna@example.com"],
            status: status, error: error, attempts: attempts, queuedAt: now - 1, notBefore: notBefore ?? now + 4,
            lastAttempt: attempts > 0 ? now : nil, preview: "Thanks, the invoice looks right.")
    }

    /// The inputs that produce a status (one per case, exhaustively).
    ///
    /// - Parameter status: The status.
    /// - Returns: The entry, the time, offline and whether its pass runs.
    private func inputs(for status: OutgoingRowStatus) -> (OutboxEntry, TimeInterval, Bool, Bool) {
        switch status {
        case .undoWindow:
            return (entry(notBefore: now + 5), TimeInterval(now), false, false)
        case .scheduled(let until):
            var scheduled: OutboxEntry = entry(notBefore: until)
            scheduled.scheduled = true
            return (scheduled, TimeInterval(now), false, false)
        case .sending:
            return (entry(notBefore: now - 1), TimeInterval(now), false, false)
        case .waiting:
            return (entry(notBefore: now - 1), TimeInterval(now), true, false)
        case .failed:
            return (entry(.failed, error: "Code: 550, Message: Mailbox unavailable", attempts: 1, notBefore: now - 1),
                    TimeInterval(now), false, false)
        }
    }

    /// Every status comes out of its inputs and has its Figma words, icon,
    /// colour and links (adding a case fails `inputs(for:)` to compile).
    func testEveryStatus() {
        let later: Int64 = now + 86_400
        let all: [OutgoingRowStatus] = [.undoWindow(secondsLeft: 5), .sending, .waiting, .failed, .scheduled(until: later)]
        for status in all {
            let (entry, time, offline, running): (OutboxEntry, TimeInterval, Bool, Bool) = inputs(for: status)
            XCTAssertEqual(OutgoingRowStatus.of(entry, now: time, offline: offline, passRunning: running), status)
        }
        let sends: String = "Sends \(LaterTimes.label(Date(timeIntervalSince1970: TimeInterval(later))))"
        XCTAssertEqual(all.map(\.text), ["Sending in 5 s", "Sending…", "Waiting for connection", "Not sent", sends])
        XCTAssertEqual(all.map(\.icon), [.clock, .clock, .cloudOff, .alert, .clock])
        XCTAssertEqual(all.map(\.tone), [.accent, .accent, .warning, .danger, .secondary])
        XCTAssertEqual(all.map(\.links), [[.undo], [], [], [.retry, .openInOutbox], []])
        XCTAssertEqual(OutgoingRowLink.allCases.map(\.title), ["Undo", "Retry", "Open in Outbox"])
    }

    /// "Sending in N s" counts the seconds left, rounded up, then reads "Sending…".
    func testCountdown() {
        let queued: OutboxEntry = entry(notBefore: now + 5)
        /// The text at a time.
        func text(_ time: TimeInterval) -> String {
            OutgoingRowStatus.of(queued, now: time, offline: false, passRunning: false).text
        }
        let start: TimeInterval = TimeInterval(now)
        XCTAssertEqual(text(start), "Sending in 5 s")
        XCTAssertEqual(text(start + 0.4), "Sending in 5 s")
        XCTAssertEqual(text(start + 1), "Sending in 4 s")
        XCTAssertEqual(text(start + 2), "Sending in 3 s")
        XCTAssertEqual(text(start + 3), "Sending in 2 s")
        XCTAssertEqual(text(start + 4.9), "Sending in 1 s")
        XCTAssertEqual(text(start + 5), "Sending…")
    }

    /// The undo window wins while it lasts, even offline or with a pass running.
    func testUndoWindowWinsWhileItLasts() {
        let queued: OutboxEntry = entry(notBefore: now + 3)
        XCTAssertEqual(OutgoingRowStatus.of(queued, now: TimeInterval(now), offline: true, passRunning: false), .undoWindow(secondsLeft: 3))
        XCTAssertEqual(OutgoingRowStatus.of(queued, now: TimeInterval(now), offline: false, passRunning: true), .undoWindow(secondsLeft: 3))
    }

    /// Sending: queued past the window and online, whether its pass runs or
    /// it was not tried yet (the Outbox's "Waiting to send").
    func testSendingCoversPassRunningAndNotTriedYet() {
        let due: OutboxEntry = entry(notBefore: now)
        XCTAssertEqual(OutgoingRowStatus.of(due, now: TimeInterval(now), offline: false, passRunning: true), .sending)
        XCTAssertEqual(OutgoingRowStatus.of(due, now: TimeInterval(now), offline: false, passRunning: false), .sending)
    }

    /// Failed as the Outbox reads it: refused for good (also offline), or
    /// queued after a failed attempt until retried; offline, a queued retry waits.
    func testFailedAgreesWithTheOutbox() {
        let refused: OutboxEntry = entry(.failed, error: "Code: 550, Message: Mailbox unavailable", attempts: 1, notBefore: now - 1)
        XCTAssertEqual(OutgoingRowStatus.of(refused, now: TimeInterval(now), offline: true, passRunning: false), .failed)
        let retrying: OutboxEntry = entry(.queued, error: "network error: reset", attempts: 2, notBefore: now - 1)
        XCTAssertEqual(OutgoingRowStatus.of(retrying, now: TimeInterval(now), offline: false, passRunning: false), .failed)
        XCTAssertEqual(OutgoingRowStatus.of(retrying, now: TimeInterval(now), offline: true, passRunning: false), .waiting)
        XCTAssertEqual(OutgoingRowStatus.of(retrying, now: TimeInterval(now), offline: false, passRunning: true), .sending)
    }

    /// A message the core is handing to the server reads "Sending…", with no links.
    func testAMessageBeingSentIsSending() {
        let sending: OutboxEntry = entry(.sending, notBefore: now - 1)
        XCTAssertEqual(OutgoingRowStatus.of(sending, now: TimeInterval(now), offline: true, passRunning: false), .sending)
        XCTAssertEqual(OutgoingRowStatus.of(sending, now: TimeInterval(now), offline: false, passRunning: true), .sending)
        XCTAssertEqual(OutgoingRowStatus.sending.links, [])
    }

    /// The phase given (a snapshot's) decides past the window.
    func testPhaseDecidesPastTheWindow() {
        let due: OutboxEntry = entry(notBefore: now - 1)
        XCTAssertEqual(OutgoingRowStatus.of(due, phase: .waiting(attempts: 0), now: TimeInterval(now)), .waiting)
        XCTAssertEqual(OutgoingRowStatus.of(due, phase: .queued, now: TimeInterval(now)), .sending)
        XCTAssertEqual(OutgoingRowStatus.of(due, phase: .failed(short: "", plain: "", attempts: 1), now: TimeInterval(now)), .failed)
    }

    /// The row's text is the first line of the message's start.
    func testSnippetIsTheFirstLine() {
        var waiting: OutboxEntry = entry()
        waiting.preview = "\nThanks, the invoice looks right.\nTwo small things"
        XCTAssertEqual(OutgoingMessageRow.snippet(of: waiting), "Thanks, the invoice looks right.")
    }
}
