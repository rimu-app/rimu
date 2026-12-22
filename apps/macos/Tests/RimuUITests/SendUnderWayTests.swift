import RimuCore
import XCTest

@testable import RimuUI

/// Edits made while a Send is under way: what is queued was checked, and
/// no edit is lost (the reviews of the twenty-fifth to twenty-ninth
/// reply in docs/outgoing-signing-review.md).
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
        let held: Bool = await compose.holdForQueueing() == .held
        XCTAssertTrue(held)
        compose.setMarkdown("New text")
        XCTAssertEqual(compose.draft.markdown, "Old text")
        compose.endHold(queued: nil)
        compose.setMarkdown("New text")
        XCTAssertEqual(compose.draft.markdown, "New text")
    }

    /// A compose window with one draft.
    ///
    /// - Parameter markdown: The text.
    /// - Returns: The fake, the app model and the editor.
    private func makeEditor(_ markdown: String) async throws -> (FakeMailService, AppModel, ComposeModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.openCompose(ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Plan", markdown: markdown), focus: .body)
        return (service, model, try XCTUnwrap(model.compose.models.values.first))
    }

    /// Press Send while the draft's first save runs, and wait until the
    /// Send waits for that save.
    ///
    /// - Parameters:
    ///   - compose: The editor.
    ///   - service: The fake.
    /// - Returns: The Send.
    private func sendDuringFirstSave(_ compose: ComposeModel, _ service: FakeMailService) async throws -> Task<Int64?, Never> {
        service.saveDelay = 0.2
        Task { @MainActor in await compose.saveNow(force: true) }
        try await Task.sleep(for: .milliseconds(30))
        let send: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
        try await QuickReplyFixtures.waitUntil { compose.phase == .sending }
        return send
    }

    /// An image is added while the changed text of a Send is checked, and
    /// removed before that check ends, or while the image is made
    /// smaller: it is not in the message. An image that stays is.
    func testAnImageRemovedDuringASendIsNotInTheMessage() async throws {
        for removal in ["during the check", "during the reduction", "never"] {
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("First")
            let check: HeldCall = HeldCall()
            service.attachmentMentions.setRule { _, markdown in
                if markdown == "Second" {
                    check.wait()
                }
                return nil
            }
            let sending: Task<Int64?, Never> = try await sendDuringFirstSave(compose, service)
            compose.setMarkdown("Second")
            try await QuickReplyFixtures.waitUntil { check.isWaiting }
            XCTAssertEqual(model.compose.models.count, 1, removal)
            compose.attach([IncomingFile(filename: "private.png", mime: "image/png", data: Data([1, 2, 3]))])
            let photo: ComposeAttachment = try XCTUnwrap(compose.draft.attachments.first)
            await compose.imageReductionsSettled()
            compose.imageReductionOffers[photo.id] = true
            let key: ImageReductionKey = ImageReductionKey(attachment: photo.id, limit: compose.imageReductionLimit(for: photo))
            compose.imageReductions[key] = nil
            let gate: Gate = Gate()
            compose.imageReductionTasks[key] = Task { @MainActor in
                while !gate.isOpen {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return .noSaving
            }
            compose.draft.attachments[0].reducesFileSize = true
            if removal == "during the check" {
                compose.removeAttachment(photo.id)
            }
            check.release()
            try await Task.sleep(for: .milliseconds(100))
            if removal == "during the reduction" {
                XCTAssertEqual(compose.phase, .sending, removal)
                compose.removeAttachment(photo.id)
            }
            gate.isOpen = true
            let sent: Int64? = await sending.value

            XCTAssertNotNil(sent, removal)
            XCTAssertEqual(service.sentDrafts.map(\.markdown), ["Second"], removal)
            XCTAssertEqual(
                service.sentDrafts.first?.attachments.map(\.filename), removal == "never" ? ["private.png"] : [], removal)
        }
    }

    /// "Remove" on the forwarded original does nothing while the core has
    /// the message: after a failure the card still shows the original the
    /// draft holds, and removing it then keeps it out of the next Send.
    func testAnOriginalKeptByAFailedSendStaysShown() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        var draft: ComposeDraft = ComposeDraft(info: try service.forwardDraft(messageId: 2))
        draft.to = "anna@example.com"
        model.openCompose(draft, focus: .body)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        await compose.renderQuoted()
        XCTAssertNotNil(compose.shownQuotedRendering)
        service.sendDelay = 0.3
        service.failSend(with: RimuError.Storage(message: "disk full"))
        let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
        try await QuickReplyFixtures.waitUntil { compose.isHandedOff }
        compose.removeQuotedOriginal()
        XCTAssertNotNil(compose.shownQuotedRendering)
        let failed: Int64? = await sending.value
        XCTAssertNil(failed)
        XCTAssertNotNil(compose.draft.quoted)
        XCTAssertNotNil(compose.shownQuotedRendering)

        compose.removeQuotedOriginal()
        XCTAssertNil(compose.shownQuotedRendering)
        service.sendDelay = 0
        service.failSend(with: nil)
        let sent: Int64? = await compose.send()
        XCTAssertNotNil(sent)
        XCTAssertEqual(service.sentDrafts.count, 1)
        XCTAssertNil(service.sentDrafts.first?.quoted)
    }

    /// The text changes from a word about a file to an unfilled field
    /// while the check of a Send, or of a change during it, reads the
    /// word: the warning names the field, and only a press after that
    /// sends it, at the time first picked.
    func testAWarningIsAboutTheTextTheDraftHolds() async throws {
        for duringSend in [false, true] {
            let name: String = "during the send: \(duringSend)"
            let mention: String = "I have attached the file."
            let field: String = "Dear {first name}"
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) =
                try await makeEditor(duringSend ? "Hello" : mention)
            let check: HeldCall = HeldCall()
            service.attachmentMentions.setRule { _, markdown in
                guard markdown == mention else {
                    return nil
                }
                check.wait()
                return "attached"
            }
            let clock: ContinuousClock.Instant = .now
            var later: Duration = .zero
            compose.attachmentWarning.now = { clock + later }
            let time: Date? = duringSend ? nil : Date(timeIntervalSinceNow: 86_400)
            let sending: Task<Int64?, Never>
            if duringSend {
                sending = try await sendDuringFirstSave(compose, service)
                compose.setMarkdown(mention)
            } else {
                sending = Task { @MainActor in await compose.send(at: time) }
            }
            try await QuickReplyFixtures.waitUntil { check.isWaiting }
            compose.setMarkdown(field)
            check.release()
            let held: Int64? = await sending.value

            XCTAssertNil(held, name)
            XCTAssertEqual(compose.attachmentWarning.finding, .field("{first name}"), name)
            XCTAssertTrue(compose.attachmentWarning.isRefused, name)
            XCTAssertEqual(compose.attachmentWarning.refusedSchedule, time, name)
            XCTAssertTrue(service.sentDrafts.isEmpty, name)
            later = .seconds(1)
            let sent: Int64? = await compose.send()
            XCTAssertNotNil(sent, name)
            XCTAssertEqual(compose.sentScheduledFor, time, name)
            // (The editor needs its app model to own the saved draft.)
            XCTAssertEqual(model.compose.models.count, 1, name)
        }
    }

    /// Two spellings of an accented letter are two texts to the check:
    /// the one written while the other is checked is checked too.
    func testAnotherSpellingOfAnAccentIsCheckedToo() async throws {
        let combining: String = "pie\u{0300}ce jointe"
        let composed: String = "pi\u{00E8}ce jointe"
        XCTAssertEqual(combining, composed)
        let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor(combining)
        let check: HeldCall = HeldCall()
        service.attachmentMentions.setRule { _, markdown in
            if markdown.utf8.elementsEqual(composed.utf8) {
                return composed
            }
            check.wait()
            return nil
        }
        let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
        try await QuickReplyFixtures.waitUntil { check.isWaiting }
        compose.setMarkdown(composed)
        check.release()
        let held: Int64? = await sending.value

        XCTAssertNil(held)
        XCTAssertEqual(compose.attachmentWarning.finding, .attachment(composed))
        XCTAssertEqual(model.compose.models.count, 1)
        XCTAssertTrue(service.sentDrafts.isEmpty)
    }

    /// An image is inserted while a Send waits for a first save, and the
    /// editor puts its reference into the text only later: the Send waits
    /// for that, or stops when no editor does it. The message has the
    /// image in its text, also when the core refused it once.
    func testASendWaitsForAnImageToBePlacedInTheText() async throws {
        for placed in ["before the save ended", "after it", "after the Send stopped"] {
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("Look:")
            if placed == "after the Send stopped" {
                compose.additionWait = .milliseconds(50)
            }
            let sending: Task<Int64?, Never> = try await sendDuringFirstSave(compose, service)
            service.failSend(with: placed == "after it" ? RimuError.Storage(message: "disk full") : nil)
            compose.insertInlineImage(IncomingFile(filename: "private.png", mime: "image/png", data: Data([1, 2, 3])))
            let reference: String = try XCTUnwrap(compose.pendingInsertion)
            /// The editor's own turn: it inserts the text and says so.
            func place() {
                compose.setMarkdown(compose.draft.markdown + reference)
                compose.insertionHandled()
            }
            if placed == "before the save ended" {
                place()
            } else if placed == "after it" {
                try await Task.sleep(for: .milliseconds(350))
                XCTAssertEqual(compose.phase, .sending, placed)
                XCTAssertFalse(compose.isHandedOff, placed)
                place()
            }
            var sent: Int64? = await sending.value
            if placed != "before the save ended" {
                XCTAssertNil(sent, placed)
                XCTAssertEqual(compose.phase, .editing, placed)
                XCTAssertTrue(service.sentDrafts.isEmpty, placed)
                XCTAssertEqual(compose.draft.attachments.count, 1, placed)
                if placed == "after the Send stopped" {
                    XCTAssertEqual(compose.pendingInsertion, reference, placed)
                    place()
                }
                service.failSend(with: nil)
                sent = await compose.send()
            }

            XCTAssertNotNil(sent, placed)
            XCTAssertEqual(service.sentDrafts.map(\.markdown), ["Look:" + reference], placed)
            let files: [DraftFile] = service.sentDrafts.first?.attachments ?? []
            XCTAssertEqual(files.count, 1, placed)
            XCTAssertEqual(files.first?.inlineCid.map(reference.contains), true, placed)
            XCTAssertEqual(model.compose.models.count, 1, placed)
        }
    }

    /// The missing attachment setting is switched while a Send is checked
    /// or waits for a first save: the setting as it is then decides, and a
    /// message held back shows why. A field the user chose to send is not
    /// asked about again; without that it holds the message back under
    /// either setting.
    func testTheSettingSwitchedDuringASendDecides() async throws {
        for turnsOn in [false, true] {
            for text in ["The file is attached.", "Dear {first name}, the file is attached."] {
                let name: String = "turns on: \(turnsOn), \(text)"
                let hasField: Bool = text.contains("{")
                let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor(text)
                let clock: ContinuousClock.Instant = .now
                var later: Duration = .zero
                compose.attachmentWarning.now = { clock + later }
                var isOn: Bool = !turnsOn
                compose.attachmentWarning.isEnabled = { isOn }
                if hasField {
                    let refused: Int64? = await compose.send()
                    XCTAssertNil(refused, name)
                    XCTAssertEqual(compose.attachmentWarning.finding, .field("{first name}"), name)
                    later = .seconds(1)
                }
                let check: HeldCall = HeldCall()
                service.attachmentMentions.setRule { _, _ in
                    check.wait()
                    return "attached"
                }
                let sending: Task<Int64?, Never>
                if turnsOn || hasField {
                    // The Send is let through at once and waits for the save.
                    check.release()
                    sending = try await sendDuringFirstSave(compose, service)
                } else {
                    sending = Task { @MainActor in await compose.send() }
                    try await QuickReplyFixtures.waitUntil { check.isWaiting }
                }
                isOn = turnsOn
                check.release()
                let sent: Int64? = await sending.value

                XCTAssertEqual(sent == nil, turnsOn, name)
                XCTAssertEqual(service.sentDrafts.count, turnsOn ? 0 : 1, name)
                XCTAssertEqual(compose.attachmentWarning.isRefused, turnsOn, name)
                if turnsOn {
                    XCTAssertNotNil(compose.attachmentWarning.line, name)
                    XCTAssertEqual(compose.attachmentWarning.finding, .attachment("attached"), name)
                }
                XCTAssertEqual(model.compose.models.count, 1, name)
            }
        }
    }

    /// Two images are inserted before the editor placed the first, and
    /// the editor reports them in either order: each keeps its place in
    /// the text, for Send and for Undo of Cancel, which wait for both.
    func testTwoImagesInsertedAtOnceKeepTheirPlaces() async throws {
        for (undoes, laterFirst) in [(false, false), (false, true), (true, false), (true, true)] {
            let name: String = "undo: \(undoes), later first: \(laterFirst)"
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("Look:")
            await compose.saveNow()
            for file in ["one.png", "two.png"] {
                compose.insertInlineImage(IncomingFile(filename: file, mime: "image/png", data: Data([1, 2, 3])))
            }
            let ending: Task<Bool, Never> = Task { @MainActor in
                undoes ? await compose.holdForQueueing() == .held : await compose.send() != nil
            }
            let first: EditorInsertion = try XCTUnwrap(compose.nextInsertion)
            compose.setMarkdown(compose.draft.markdown + first.text)
            if !laterFirst {
                compose.insertionHandled(first.id)
                // A second report of the first one says nothing about the other.
                compose.insertionHandled(first.id)
            }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(service.sentDrafts.isEmpty, name)
            XCTAssertFalse(compose.isHandedOff, name)
            if laterFirst {
                compose.insertionHandled(first.id)
            }
            let second: EditorInsertion = try XCTUnwrap(compose.nextInsertion, name)
            XCTAssertNotEqual(second, first, name)
            compose.setMarkdown(compose.draft.markdown + second.text)
            compose.insertionHandled(second.id)
            let ended: Bool = await ending.value

            XCTAssertTrue(ended, name)
            let queued: DraftInfo = try XCTUnwrap(
                undoes ? compose.savedDraftID.flatMap(service.savedDraft) : service.sentDrafts.first, name)
            XCTAssertEqual(queued.markdown, "Look:" + first.text + second.text, name)
            XCTAssertEqual(queued.attachments.map(\.filename), ["one.png", "two.png"], name)
            for file in queued.attachments {
                XCTAssertEqual(file.inlineCid.map(queued.markdown.contains), true, name)
            }
            XCTAssertEqual(model.compose.models.count, 1, name)
        }
    }

    /// Send is pressed while a template's file is read, its text already
    /// in the editor: the message goes out with the file, or stops with
    /// the reason, which goes once the file is there.
    func testASendWaitsForATemplatesFiles() async throws {
        for inTime in [true, false] {
            let name: String = "in time: \(inTime)"
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("Hello. ")
            if !inTime {
                compose.additionWait = .milliseconds(50)
            }
            let file: TemplateFileInfo = try service.storeTemplateFile(
                filename: "Terms.txt", mime: "text/plain", data: Data("terms".utf8))
            guard
                case .saved(let template) = try service.saveTemplate(
                    id: nil, name: "Terms", subject: "", markdown: "Our terms follow.", files: [file])
            else {
                return XCTFail("the fake refused the template")
            }
            let held: HeldCall = HeldCall()
            service.templateFileHook = { held.wait() }
            let inserting: Task<Void, Never> = Task { @MainActor in await compose.insertTemplate(template) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            compose.setMarkdown(compose.draft.markdown + (try XCTUnwrap(compose.pendingInsertion, name)))
            compose.insertionHandled()
            let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
            if inTime {
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertTrue(service.sentDrafts.isEmpty, name)
                held.release()
            }
            var sent: Int64? = await sending.value
            if !inTime {
                XCTAssertNil(sent, name)
                XCTAssertTrue(service.sentDrafts.isEmpty, name)
                XCTAssertEqual(compose.phase, .editing, name)
                XCTAssertEqual(compose.sendError, "Could not send: \(ComposeModel.stillAdding)", name)
                held.release()
            }
            await inserting.value
            if !inTime {
                XCTAssertNil(compose.sendError, name)
                sent = await compose.send()
            }

            XCTAssertNotNil(sent, name)
            XCTAssertEqual(service.sentDrafts.map(\.markdown), ["Hello. Our terms follow."], name)
            XCTAssertEqual(service.sentDrafts.first?.attachments.map(\.filename), ["Terms.txt"], name)
            XCTAssertEqual(model.compose.models.count, 1, name)
        }
    }

    /// The missing attachment warning is switched in Settings between a
    /// refusal for a field and the confirmation: the button and the time
    /// picked stay, and the next press schedules the message. A refusal
    /// for an attachment word ends when the warning is switched off.
    func testSwitchingTheWarningKeepsAFieldsScheduledTime() async throws {
        for turnsOn in [false, true] {
            let name: String = "turns on: \(turnsOn)"
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) =
                try await makeEditor("Dear {first name}")
            model.setWarnsAboutMissingAttachments(!turnsOn)
            let clock: ContinuousClock.Instant = .now
            var later: Duration = .zero
            compose.attachmentWarning.now = { clock + later }
            let time: Date = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86_400).rounded())
            let refused: Int64? = await compose.send(at: time)
            XCTAssertNil(refused, name)
            XCTAssertEqual(compose.attachmentWarning.sendTitle, "Schedule Anyway", name)
            model.setWarnsAboutMissingAttachments(turnsOn)

            XCTAssertEqual(compose.attachmentWarning.sendTitle, "Schedule Anyway", name)
            later = .seconds(1)
            let sent: Int64? = await compose.send()
            XCTAssertNotNil(sent, name)
            XCTAssertEqual(service.scheduledTimes, [Int64(time.timeIntervalSince1970)], name)
        }
        let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("It is attached.")
        service.attachmentMentions.setRule { _, _ in "attached" }
        let refused: Int64? = await compose.send(at: Date(timeIntervalSinceNow: 86_400))
        XCTAssertNil(refused)
        XCTAssertEqual(compose.attachmentWarning.sendTitle, "Schedule Anyway")
        model.setWarnsAboutMissingAttachments(false)
        XCTAssertEqual(compose.attachmentWarning.sendTitle, "Send")
        XCTAssertNil(compose.attachmentWarning.refusedSchedule)
    }

    /// A file is dropped on the window, and what was dropped names it only
    /// after Send, or Undo of Cancel, was asked for: the message has the
    /// file, or nothing is queued when it cannot be named in time or at
    /// all. A folder is no file and stops nothing.
    func testADroppedFileCountsFromTheDrop() async throws {
        let file: URL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("terms".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let folder: URL = FileManager.default.temporaryDirectory
        for undoes in [false, true] {
            for ending in ["named", "too late", "failed", "folder"] {
                let name: String = "undo: \(undoes), \(ending)"
                let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("Hello")
                await compose.saveNow(force: true)
                if ending == "too late" {
                    compose.additionWait = .milliseconds(50)
                }
                let held: HeldCall = HeldCall()
                let provider: NSItemProvider = NSItemProvider()
                provider.registerObject(ofClass: NSURL.self, visibility: .all) { completion in
                    DispatchQueue.global().async {
                        held.wait()
                        switch ending {
                        case "failed": completion(nil, CocoaError(.fileNoSuchFile))
                        case "folder": completion(folder as NSURL, nil)
                        default: completion(file as NSURL, nil)
                        }
                    }
                    return nil
                }
                ComposeDrop.attach([provider], to: compose)
                let asking: Task<Bool, Never> = Task { @MainActor in
                    undoes ? await compose.holdForQueueing() == .held : await compose.send() != nil
                }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertTrue(service.sentDrafts.isEmpty, name)
                if ending != "too late" {
                    held.release()
                }
                var ended: Bool = await asking.value
                if ending == "too late" || ending == "failed" {
                    XCTAssertFalse(ended, name)
                    XCTAssertEqual(compose.phase, .editing, name)
                    XCTAssertTrue(service.sentDrafts.isEmpty, name)
                    if !undoes {
                        XCTAssertNotNil(compose.sendError, name)
                    }
                    held.release()
                    try await QuickReplyFixtures.waitUntil { !compose.isAdding }
                    ended = undoes ? await compose.holdForQueueing() == .held : await compose.send() != nil
                }

                XCTAssertTrue(ended, name)
                let queued: DraftInfo = try XCTUnwrap(
                    undoes ? compose.savedDraftID.flatMap(service.savedDraft) : service.sentDrafts.first, name)
                let expected: [String] = ending == "named" || ending == "too late" ? [file.lastPathComponent] : []
                XCTAssertEqual(queued.attachments.map(\.filename), expected, name)
                XCTAssertEqual(model.compose.models.count, 1, name)
            }
        }
    }

    /// A template's file cannot be read while a Send, or Undo of Cancel,
    /// waits for it: nothing is queued and the draft says why. Asked for
    /// again, the message goes without it.
    func testAFileThatCannotBeAddedStopsAWaitingSend() async throws {
        for undoes in [false, true] {
            let name: String = "undo: \(undoes)"
            let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("Hello. ")
            await compose.saveNow(force: true)
            let template: TemplateInfo = try storeTemplate("Our terms follow.", file: "Terms.txt", in: service)
            let held: HeldCall = HeldCall()
            service.templateFileHook = { held.wait() }
            let inserting: Task<Void, Never> = Task { @MainActor in await compose.insertTemplate(template) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            compose.setMarkdown(compose.draft.markdown + (try XCTUnwrap(compose.pendingInsertion, name)))
            compose.insertionHandled()
            let asking: Task<Bool, Never> = Task { @MainActor in
                undoes ? await compose.holdForQueueing() == .held : await compose.send() != nil
            }
            try await Task.sleep(for: .milliseconds(100))
            service.templateStore.loseFiles()
            held.release()
            var ended: Bool = await asking.value
            await inserting.value

            XCTAssertFalse(ended, name)
            XCTAssertEqual(compose.phase, .editing, name)
            XCTAssertTrue(service.sentDrafts.isEmpty, name)
            XCTAssertNotNil(compose.attachmentNotice, name)
            XCTAssertEqual(compose.sendError, undoes ? nil : compose.attachmentNotice, name)
            ended = undoes ? await compose.holdForQueueing() == .held : await compose.send() != nil
            XCTAssertTrue(ended, name)
            XCTAssertEqual(model.compose.models.count, 1, name)
        }
    }

    /// Store a template with one file.
    ///
    /// - Parameters:
    ///   - text: Its text.
    ///   - file: The file's name, or `nil` for none.
    ///   - service: The fake.
    /// - Returns: The template.
    private func storeTemplate(_ text: String, file: String?, in service: FakeMailService) throws -> TemplateInfo {
        let files: [TemplateFileInfo] = try file.map {
            [try service.storeTemplateFile(filename: $0, mime: "text/plain", data: Data("terms".utf8))]
        } ?? []
        guard
            case .saved(let template) = try service.saveTemplate(
                id: nil, name: text, subject: "", markdown: text, files: files)
        else {
            throw XCTSkip("the fake refused the template")
        }
        return template
    }

    /// Two templates are asked for, and the values of the second one's
    /// fields are known first: they are inserted in the order asked for.
    func testTemplatesAreInsertedInTheOrderAskedFor() async throws {
        let (service, model, compose): (FakeMailService, AppModel, ComposeModel) = try await makeEditor("")
        let first: TemplateInfo = try storeTemplate("First.", file: nil, in: service)
        let second: TemplateInfo = try storeTemplate("Second.", file: nil, in: service)
        let held: HeldCall = HeldCall()
        service.suggestHook = { held.wait() }
        let one: Task<Void, Never> = Task { @MainActor in await compose.insertTemplate(first) }
        try await QuickReplyFixtures.waitUntil { held.isWaiting }
        service.suggestHook = nil
        await compose.insertTemplate(second)
        XCTAssertNil(compose.nextInsertion)
        held.release()
        await one.value
        while let next = compose.nextInsertion {
            compose.setMarkdown(compose.draft.markdown + next.text)
            compose.insertionHandled(next.id)
        }
        let sent: Int64? = await compose.send()

        XCTAssertNotNil(sent)
        XCTAssertEqual(service.sentDrafts.map(\.markdown), ["First.Second."])
        XCTAssertEqual(model.compose.models.count, 1)
    }

    /// A quick reply's Send stops for an image not placed yet, and the
    /// app says so. The notice goes once the image is placed, and does not
    /// come back after the retry; another notice shown meanwhile stays.
    func testAQuickRepliesFailureGoesOnceItIsSolved() async throws {
        for other in [nil, "Could not mark as read"] as [String?] {
            let name: String = other ?? "no other notice"
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(.reply, to: 3)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("Look:")
            quick.compose.additionWait = .milliseconds(50)
            quick.compose.insertInlineImage(IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3])))
            await model.sendQuickReply()
            XCTAssertNil(model.undo.offer, name)
            XCTAssertEqual(model.notice, "Could not send: \(ComposeModel.stillAdding)", name)
            XCTAssertTrue(service.sentDrafts.isEmpty, name)
            if let other {
                model.notice = other
            }
            quick.setUserText("Look:" + (try XCTUnwrap(quick.compose.pendingInsertion, name)))
            quick.compose.insertionHandled()
            XCTAssertEqual(model.notice, other, name)
            await model.sendQuickReply()
            XCTAssertEqual(service.sentDrafts.count, 1, name)
            model.undo.dismiss()
            XCTAssertEqual(model.notice, other, name)
        }
    }

    /// A file could not be attached to a quick reply: the app's notice goes
    /// once it is attached, or the message went without it, and does not
    /// come back when the bar is dismissed.
    func testAQuickRepliesReadErrorGoesOnceTheFileIsAttached() async throws {
        for attachesAgain in [true, false] {
            for whileSending in [true, false] {
                let name: String = "attaches again: \(attachesAgain), while sending: \(whileSending)"
                let file: URL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
                defer { try? FileManager.default.removeItem(at: file) }
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                await model.openQuickReply(.reply, to: 3)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                quick.setUserText("Here it is.")
                if whileSending {
                    quick.compose.beginAddition()
                    let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
                    try await QuickReplyFixtures.waitUntil { quick.compose.phase == .sending }
                    await quick.compose.attach(urls: [file])
                    quick.compose.endAddition()
                    await sending.value
                    XCTAssertNotNil(quick.compose.sendError, name)
                } else {
                    await quick.compose.attach(urls: [file])
                }
                XCTAssertNotNil(model.notice, name)
                XCTAssertTrue(service.sentDrafts.isEmpty, name)
                if attachesAgain {
                    try Data("terms".utf8).write(to: file)
                    await quick.compose.attach(urls: [file])
                    XCTAssertNil(model.notice, name)
                    XCTAssertNil(quick.compose.sendError, name)
                }
                await model.sendQuickReply()
                XCTAssertEqual(
                    service.sentDrafts.map { $0.attachments.map(\.filename) },
                    [attachesAgain ? [file.lastPathComponent] : []], name)
                model.undo.dismiss()
                XCTAssertNil(model.notice, name)
            }
        }
    }

    /// A file could not be attached to a quick reply, which is then moved
    /// into the full editor and sent without it: the app's notice goes, and
    /// does not come back when the bar is dismissed. A newer notice about
    /// something else stays.
    func testANoticeGoesWithAReplySentFromTheFullEditor() async throws {
        for other in [nil, "Could not mark as read"] as [String?] {
            let name: String = other ?? "no other notice"
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(.reply, to: 3)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
            quick.setUserText("Here it is.")
            await quick.compose.attach(urls: [URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")])
            XCTAssertNotNil(model.notice, name)
            if let other {
                model.notice = other
            }
            model.openQuickReplyInFullEditor()
            let sent: Int64? = await quick.compose.send()

            XCTAssertNotNil(sent, name)
            XCTAssertEqual(service.sentDrafts.map(\.attachments.count), [0], name)
            model.undo.dismiss()
            XCTAssertEqual(model.notice, other, name)
        }
    }

    /// Two replies, in the mailbox and in a tab, stop for the same reason:
    /// solving the first leaves the notice, which is about the second, and
    /// solving that one takes it away.
    func testANoticeGoesWithTheReplyItIsAbout() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addMessages([4], to: 10, read: true)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        var replies: [QuickReplyModel] = []
        for target in [3, 4] as [UInt64] {
            if target == 4 {
                await model.openInNewTab(4)
            }
            await model.openQuickReply(.reply, to: target)
            let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply)
            quick.setUserText("Look:")
            quick.compose.additionWait = .milliseconds(50)
            quick.compose.insertInlineImage(IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3])))
            await model.sendQuickReply()
            XCTAssertEqual(quick.compose.sendError, model.notice)
            replies.append(quick)
        }
        let notice: String = try XCTUnwrap(model.notice)
        XCTAssertFalse(replies[0] === replies[1])

        replies[0].compose.insertionHandled()
        XCTAssertNil(replies[0].compose.sendError)
        XCTAssertEqual(model.notice, notice)
        XCTAssertEqual(replies[1].compose.sendError, notice)
        replies[1].compose.insertionHandled()
        XCTAssertNil(model.notice)
    }

    /// A quick reply whose Send failed is discarded: its notice goes with
    /// it, and does not come back when the bar is dismissed. A newer notice
    /// about something else stays. The same goes for a reply that was
    /// moved into the full editor first.
    func testADiscardedRepliesFailureGoesWithIt() async throws {
        for (failure, inWindow) in [("a file", false), ("a file", true), ("the queue", false), ("the queue", true)] {
            for other in [nil, "Could not mark as read"] as [String?] {
                let name: String = "\(failure), in a window: \(inWindow), \(other ?? "no other notice")"
                let service: FakeMailService = QuickReplyFixtures.makeService()
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                await model.openQuickReply(.reply, to: 3)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                quick.setUserText("Here it is.")
                if failure == "a file" {
                    quick.compose.beginAddition()
                    let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
                    try await QuickReplyFixtures.waitUntil { quick.compose.phase == .sending }
                    await quick.compose.attach(urls: [URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")])
                    quick.compose.endAddition()
                    await sending.value
                } else {
                    service.failSend(with: RimuError.Storage(message: "disk full"))
                    await model.sendQuickReply()
                }
                XCTAssertEqual(model.notice, quick.compose.sendError, name)
                XCTAssertNotNil(model.notice, name)
                if let other {
                    model.notice = other
                }
                if inWindow {
                    model.openQuickReplyInFullEditor()
                    await quick.compose.discard()
                } else {
                    await model.discardQuickReply()
                }
                XCTAssertTrue(quick.compose.isDiscarded, name)
                model.undo.dismiss()
                XCTAssertEqual(model.notice, other, name)
            }
        }
    }

    /// A file dropped on a quick reply cannot be read, which shows only
    /// after the reply was discarded: nothing is said about it.
    func testADiscardedReplyReportsNoLateFailure() async throws {
        for other in [nil, "Could not mark as read"] as [String?] {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(.reply, to: 3)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("Here it is.")
            model.notice = other
            XCTAssertTrue(
                quick.compose.takeDrop(inline: [], attach: [URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")]))
            await model.discardQuickReply()
            try await QuickReplyFixtures.waitUntil { quick.compose.failedAdditions == 1 }
            model.undo.dismiss()
            XCTAssertEqual(model.notice, other)
        }
    }
}
