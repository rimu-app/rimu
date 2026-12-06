import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The Outbox's wording (Figma "13 · Outbox" 149:14967, offline 149:15400):
/// pure functions over the core's outbox entries.
final class OutboxPresentationTests: XCTestCase {
    /// 2026-11-30 10:04:00 UTC.
    private let now: Int64 = 1_796_033_040
    /// UTC.
    private let calendar: Calendar = {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// An entry.
    ///
    /// - Parameters:
    ///   - status: Its status.
    ///   - error: The last failure.
    ///   - attempts: Failed attempts.
    ///   - notBefore: When it becomes due.
    /// - Returns: The entry.
    private func entry(
        _ status: OutboxStatus = .queued, error: String? = nil, attempts: UInt32 = 0, notBefore: Int64? = nil
    ) -> OutboxEntry {
        OutboxEntry(
            id: 1, accountId: 1, fromAddress: "gleb@work.example", subject: "Re: Q1 roadmap draft",
            recipients: ["t.ruiz@old-domain.example"], status: status, error: error, attempts: attempts, queuedAt: now - 120,
            notBefore: notBefore ?? now - 115, lastAttempt: attempts > 0 ? now - 120 : nil)
    }

    /// A refusal as the core stores it (the SMTP reply's description).
    private let refusal: String = "Code: 550, Enhanced code: 5.1.1, Message: Mailbox unavailable"

    /// Short reasons for the list, plain reasons for the strip.
    func testReasons() {
        XCTAssertEqual(OutboxPresentation.shortReason(refusal, host: nil), "550 mailbox unavailable")
        XCTAssertEqual(
            OutboxPresentation.plainReason(refusal, host: nil), "the server said the mailbox does not exist (550)")
        let other: String = "Code: 552, Enhanced code: 5.3.4, Message: Message size exceeds fixed limit. Please try again."
        XCTAssertEqual(OutboxPresentation.shortReason(other, host: nil), "552 message size exceeds fixed limit")
        XCTAssertEqual(OutboxPresentation.plainReason(other, host: nil), "the server said message size exceeds fixed limit (552)")
        XCTAssertEqual(OutboxPresentation.shortReason("login failed: Code: 535, Message: bad", host: nil), "sign-in expired")
        XCTAssertEqual(OutboxPresentation.plainReason("login failed: bad", host: nil), "sign-in expired")
        XCTAssertEqual(
            OutboxPresentation.shortReason("network error: connection refused", host: "smtp.work.example"),
            "couldn't reach smtp.work.example")
        XCTAssertEqual(OutboxPresentation.shortReason("timed out after 30 s while sending", host: nil), "couldn't reach the server")
        XCTAssertEqual(OutboxPresentation.shortReason("SMTP error: Connection reset", host: "h"), "couldn't reach h")
        XCTAssertEqual(OutboxPresentation.shortReason("something odd. More text", host: nil), "something odd")
    }

    /// The phase of a row: sending, queued, waiting for the connection, failed.
    func testPhases() {
        XCTAssertEqual(OutboxPresentation.phase(entry(), now: now, offline: false, passRunning: false, host: nil), .queued)
        XCTAssertEqual(OutboxPresentation.phase(entry(), now: now, offline: false, passRunning: true, host: nil), .sending)
        XCTAssertEqual(
            OutboxPresentation.phase(entry(notBefore: now + 3), now: now, offline: false, passRunning: true, host: nil), .queued,
            "inside the undo-send delay it is not sent yet")
        XCTAssertEqual(
            OutboxPresentation.phase(entry(attempts: 2), now: now, offline: true, passRunning: false, host: nil), .waiting(attempts: 2))
        XCTAssertEqual(
            OutboxPresentation.phase(entry(.failed, error: refusal, attempts: 3), now: now, offline: false, passRunning: false, host: nil),
            .failed(short: "550 mailbox unavailable", plain: "the server said the mailbox does not exist (550)", attempts: 3))
        XCTAssertEqual(
            OutboxPresentation.phase(
                entry(.queued, error: "Code: 451, Enhanced code: 4.3.0, Message: Try later", attempts: 1), now: now, offline: false,
                passRunning: false, host: nil),
            .failed(short: "451 try later", plain: "the server said try later (451)", attempts: 1),
            "a retried message whose last attempt failed reads as failed, as in the frame")
        XCTAssertEqual(
            OutboxPresentation.phase(entry(.failed, error: refusal, attempts: 3), now: now, offline: true, passRunning: false, host: nil),
            .failed(short: "550 mailbox unavailable", plain: "the server said the mailbox does not exist (550)", attempts: 3),
            "a refused message stays failed while offline")
    }

    /// A message the core is handing to the server reads "Sending…" whatever else holds.
    func testAMessageBeingSentIsSending() {
        for offline in [false, true] {
            for passRunning in [false, true] {
                XCTAssertEqual(
                    OutboxPresentation.phase(
                        entry(.sending, error: "network error: reset", attempts: 1), now: now, offline: offline,
                        passRunning: passRunning, host: nil),
                    .sending)
            }
        }
        XCTAssertFalse(RowMenu.outgoingHasMenu(.sending), "no Cancel or Edit from the row's menu")
        XCTAssertFalse(OutboxPresentation.strip(.sending).links.contains(.edit))
    }

    /// The "may have been delivered" text the core stores reads as its first sentence.
    func testAPossiblyDeliveredMessageSaysSo() {
        let text: String = "May have been delivered; check Sent before retrying. SMTP error: Connection reset"
        XCTAssertEqual(OutboxPresentation.shortReason(text, host: nil), "May have been delivered; check Sent before retrying")
        XCTAssertEqual(
            OutboxPresentation.phase(entry(.failed, error: text, attempts: 1), now: now, offline: false, passRunning: false, host: nil),
            .failed(
                short: "May have been delivered; check Sent before retrying",
                plain: "May have been delivered; check Sent before retrying", attempts: 1))
    }

    /// Row snippets and their tones.
    func testSnippets() {
        XCTAssertEqual(OutboxPresentation.snippet(.sending), "Sending…")
        XCTAssertEqual(OutboxPresentation.snippet(.queued), "Queued · not tried yet")
        XCTAssertEqual(OutboxPresentation.snippet(.waiting(attempts: 2)), "Waiting for connection · tried 2 times")
        XCTAssertEqual(OutboxPresentation.snippet(.waiting(attempts: 0)), "Waiting for connection · not tried yet")
        XCTAssertEqual(
            OutboxPresentation.snippet(.failed(short: "550 mailbox unavailable", plain: "", attempts: 3)),
            "Failed · 550 mailbox unavailable · tried 3 times")
        XCTAssertEqual(OutboxPresentation.tried(1), "tried 1 time")
        XCTAssertEqual(OutboxPresentation.tone(.sending), .accent)
        XCTAssertEqual(OutboxPresentation.tone(.queued), .secondary)
        XCTAssertEqual(OutboxPresentation.tone(.waiting(attempts: 0)), .warning)
        XCTAssertEqual(OutboxPresentation.tone(.failed(short: "", plain: "", attempts: 1)), .danger)
    }

    /// "To: <first name>" with " +N" for more recipients; the address without a name.
    func testSenderLine() {
        let anna: Person = Person(name: "Anna Petrova", email: "anna@example.com")
        XCTAssertEqual(OutboxPresentation.senderLine(recipients: ["anna@example.com"], people: [anna]), "To: Anna Petrova")
        XCTAssertEqual(
            OutboxPresentation.senderLine(recipients: ["anna@example.com", "b@x", "c@x"], people: [anna]), "To: Anna Petrova +2")
        XCTAssertEqual(OutboxPresentation.senderLine(recipients: ["t.ruiz@old-domain.example"], people: nil), "To: t.ruiz@old-domain.example")
        XCTAssertEqual(OutboxPresentation.senderLine(recipients: [], people: nil), "To:")
    }

    /// The strip under the subject: colours, wording and links per phase.
    func testStrip() {
        let failed: SendStatusStripState = OutboxPresentation.strip(
            .failed(short: "550 mailbox unavailable", plain: "the server said the mailbox does not exist (550)", attempts: 3))
        XCTAssertEqual(failed.kind, .failed)
        XCTAssertEqual(failed.text, "Not sent · the server said the mailbox does not exist (550)")
        XCTAssertEqual(failed.links, [.retry, .edit, .cancel])
        let offline: SendStatusStripState = OutboxPresentation.strip(.waiting(attempts: 2))
        XCTAssertEqual(offline.kind, .offline)
        XCTAssertEqual(offline.text, "Waiting for connection · sends when you are back online")
        XCTAssertEqual(OutboxPresentation.strip(.queued).text, "Queued")
        XCTAssertEqual(OutboxPresentation.strip(.queued).links, [.retry, .edit, .cancel])
        let sending: SendStatusStripState = OutboxPresentation.strip(.sending)
        XCTAssertEqual(sending.text, "Sending…")
        XCTAssertEqual(sending.links, [.cancel])
        for link in [SendStatusLink.retry, .edit, .cancel] {
            XCTAssertFalse(link.title.isEmpty)
        }
    }

    /// The meta line under the strip; the last two parts only after an attempt.
    func testMetaLine() {
        XCTAssertEqual(
            OutboxPresentation.metaLine(
                recipients: "t.ruiz@old-domain.example", account: "Work", attempts: 3, lastAttempt: now - 120, calendar: calendar),
            "To t.ruiz@old-domain.example · from Work · tried 3 times · last try 10:02")
        XCTAssertEqual(
            OutboxPresentation.metaLine(recipients: "Mira Chen", account: "Personal", attempts: 0, lastAttempt: nil, calendar: calendar),
            "To Mira Chen · from Personal")
        let people: [Person] = [Person(name: "Anna Petrova", email: "a@x"), Person(name: nil, email: "b@x")]
        XCTAssertEqual(OutboxPresentation.recipientList(people: people, bcc: ["c@x"]), "Anna Petrova, b@x, c@x")
    }

    /// The status line: "Offline · N waiting to send" while offline with mail waiting.
    func testStatusLine() {
        XCTAssertEqual(
            OutboxPresentation.statusLineText(status: .failed(.offline), base: "Offline, will retry", waiting: 2),
            "Offline · 2 waiting to send")
        XCTAssertEqual(
            OutboxPresentation.statusLineText(status: .failed(.offline), base: "Offline, will retry", waiting: 0), "Offline, will retry")
        XCTAssertEqual(OutboxPresentation.statusLineText(status: .syncing, base: "Syncing…", waiting: 3), "Syncing…")
    }
}
