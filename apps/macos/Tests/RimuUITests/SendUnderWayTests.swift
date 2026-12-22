import RimuCore
import XCTest

@testable import RimuUI

/// Edits made while a Send is under way: what is queued was checked, and
/// no edit is lost (the review of the twenty-fifth reply in
/// docs/outgoing-signing-review.md).
@MainActor
final class SendUnderWayTests: XCTestCase {
    /// A compose window over a fake, with a photo to be reduced whose
    /// reduction is held until `release` is called.
    ///
    /// - Parameter markdown: The text.
    /// - Returns: The fake, the app model, the editor and `release`.
    private func makeWindow(
        _ markdown: String
    ) async throws -> (service: FakeMailService, model: AppModel, compose: ComposeModel, release: @MainActor () -> Void) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.openCompose(
            ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Photo", markdown: markdown), focus: .body)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        compose.attach([IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3]))])
        compose.imageReductionOffers[compose.draft.attachments[0].id] = true
        compose.draft.attachments[0].reducesFileSize = true
        let photo: ComposeAttachment = compose.draft.attachments[0]
        let key: ImageReductionKey = ImageReductionKey(attachment: photo.id, limit: compose.imageReductionLimit(for: photo))
        await compose.imageReductionsSettled()
        compose.imageReductions[key] = nil
        let gate: Gate = Gate()
        compose.imageReductionTasks[key] = Task { @MainActor in
            while !gate.isOpen {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return .noSaving
        }
        return (service, model, compose, { gate.isOpen = true })
    }

    /// Holds the reduction.
    @MainActor
    private final class Gate {
        /// Whether it may end.
        var isOpen: Bool = false
    }

    /// The text is changed while an image is prepared for a Send. A field
    /// left to fill in holds the message back as it does before a Send,
    /// and the next press sends it anyway; a harmless edit is sent. "Send
    /// Anyway" is for the text as it was then: a changed one with a
    /// field is held back again.
    func testTextChangedWhileAnImageIsPreparedIsCheckedToo() async throws {
        let cases: [(first: String, then: String, held: Bool)] = [
            ("Dear Anna", "Dear {first name}", true),
            ("Dear Anna", "Dear Anna, hello", false),
            ("Dear {first name}", "Dear Anna", false),
            ("Dear {first name}", "Dear {first name}, on {date}", true),
        ]
        for (first, then, held) in cases {
            let (service, _, compose, release) = try await makeWindow(first)
            let clock: ContinuousClock.Instant = .now
            var later: Duration = .zero
            compose.attachmentWarning.now = { clock + later }
            if first.contains("{") {
                let refused: Int64? = await compose.send()
                XCTAssertNil(refused, then)
                later = .seconds(1)
            }
            let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
            try await QuickReplyFixtures.waitUntil { compose.phase == .sending }
            compose.setMarkdown(then)
            release()
            let sent: Int64? = await sending.value

            XCTAssertEqual(sent == nil, held, then)
            XCTAssertEqual(service.sentDrafts.map(\.markdown), held ? [] : [then], then)
            if held {
                XCTAssertEqual(compose.phase, .editing, then)
                XCTAssertNotNil(compose.attachmentWarning.line, then)
                later += .seconds(1)
                let anyway: Int64? = await compose.send()
                XCTAssertNotNil(anyway, then)
                XCTAssertEqual(service.sentDrafts.map(\.markdown), [then], then)
            }
        }
    }

    /// The core has the message and has not answered yet: the text, the
    /// recipients and the files stay as they were handed over. After a
    /// failure the editor takes edits again, and a file read meanwhile is
    /// attached; after a success nothing is left behind.
    func testNoEditIsTakenWhileTheCoreHasTheMessage() async throws {
        let file: URL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("late".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for fails in [false, true] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            model.openCompose(ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Hi", markdown: "Old text"), focus: .body)
            let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            await compose.saveNow()
            service.sendDelay = 0.3
            service.failSend(with: fails ? RimuError.Storage(message: "disk full") : nil)
            let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
            try await QuickReplyFixtures.waitUntil { compose.isHandedOff }
            XCTAssertFalse(compose.acceptsEdits)
            compose.setMarkdown("New text")
            compose.setSubject("New subject")
            compose.setAddresses(.cc, "team@example.com")
            XCTAssertFalse(compose.attach([IncomingFile(filename: "a.txt", mime: "text/plain", data: Data([1]))]))
            XCTAssertNil(compose.addInlineImage(IncomingFile(filename: "a.png", mime: "image/png", data: Data([1]))))
            let attaching: Task<Void, Never> = Task { @MainActor in await compose.attach(urls: [file]) }
            XCTAssertEqual(compose.draft.markdown, "Old text")
            XCTAssertEqual(compose.draft.subject, "Hi")
            XCTAssertEqual(compose.draft.info().cc, [])
            let sent: Int64? = await sending.value
            await attaching.value

            XCTAssertEqual(sent == nil, fails)
            XCTAssertEqual(compose.draft.markdown, "Old text")
            if fails {
                XCTAssertEqual(compose.draft.attachments.map(\.filename), [file.lastPathComponent])
                compose.setMarkdown("New text")
                await compose.saveNow()
                let draftID: Int64 = try XCTUnwrap(compose.savedDraftID)
                XCTAssertEqual(service.savedDraft(draftID)?.markdown, "New text")
            } else {
                XCTAssertEqual(service.sentDrafts.map(\.markdown), ["Old text"])
                XCTAssertEqual(service.sentDrafts.first?.cc, [])
                compose.setMarkdown("Too late")
                XCTAssertEqual(compose.draft.markdown, "Old text")
                XCTAssertEqual(service.savedDraftCount, 0)
            }
        }
    }

    /// Undo of Cancel queues the saved draft of an open editor: no edit
    /// is taken from the time it is saved for that until it is given back.
    func testNoEditIsTakenWhileAnEditorIsHeldForUndo() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.openCompose(ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Hi", markdown: "Old text"), focus: .body)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        await compose.saveNow(force: true)
        let held: Bool = await compose.holdForQueueing()
        XCTAssertTrue(held)
        compose.setMarkdown("New text")
        XCTAssertEqual(compose.draft.markdown, "Old text")
        compose.endHold(queued: nil)
        compose.setMarkdown("New text")
        XCTAssertEqual(compose.draft.markdown, "New text")
    }
}
