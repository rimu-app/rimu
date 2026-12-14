import RimuCore
import XCTest

@testable import RimuUI

/// What the app says to assistive technology: undo bars, error toasts and
/// messages that have just failed to send.
@MainActor
final class AnnouncerTests: XCTestCase {
    /// What was said during a test.
    private var said: [String] = []
    /// The real way of posting, put back after each test.
    private var original: (@MainActor (String) -> Void)?

    /// Record announcements instead of posting them.
    override func setUp() async throws {
        original = Announcer.post
        said = []
        Announcer.post = { [weak self] text in self?.said.append(text) }
    }

    /// Put the real way of posting back.
    override func tearDown() async throws {
        if let original {
            Announcer.post = original
        }
    }

    /// An Outbox entry.
    ///
    /// - Parameters:
    ///   - id: Its id.
    ///   - subject: Its subject.
    ///   - status: Its state.
    /// - Returns: The entry.
    private func entry(_ id: Int64, subject: String, status: OutboxStatus) -> OutboxEntry {
        OutboxEntry(
            id: id, accountId: 1, fromAddress: "", subject: subject, recipients: ["a@x"], status: status, error: nil,
            attempts: 0, queuedAt: 100, notBefore: 100, lastAttempt: nil, preview: "", scheduled: false)
    }

    /// A message is trimmed, and an empty one is not said.
    func testSayTrimsAndSkipsEmptyText() {
        Announcer.say("  Archived \n")
        Announcer.say("   ")
        XCTAssertEqual(said, ["Archived"])
    }

    /// An undo bar and a bar that only reports are spoken as they appear.
    func testUndoBarsAreSpoken() {
        let undo: UndoModel = UndoModel(window: .seconds(60))
        undo.present(UndoOffer(kind: .move(.single(1), messageID: 1), label: "Archived"))
        undo.announce(UndoOffer(kind: .done, label: "Unsubscribe request sent"))
        XCTAssertEqual(said, ["Archived", "Unsubscribe request sent"])
    }

    /// Only a message that has just failed is spoken, once.
    func testNewlyFailedSendsAreSpoken() {
        let before: [OutboxEntry] = [
            entry(1, subject: "Report", status: .sending), entry(2, subject: "Old", status: .failed),
        ]
        let after: [OutboxEntry] = [
            entry(1, subject: "Report", status: .failed), entry(2, subject: "Old", status: .failed),
            entry(3, subject: " ", status: .failed), entry(4, subject: "Fine", status: .queued),
        ]
        XCTAssertEqual(
            OutboxModel.failureAnnouncements(old: before, new: after), ["Message not sent: Report", "Message not sent"])
        XCTAssertEqual(OutboxModel.failureAnnouncements(old: after, new: after), [])
    }
}
