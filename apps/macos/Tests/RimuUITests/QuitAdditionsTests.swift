import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Files, images and templates still on their way into a draft when the app is asked to quit.
@MainActor
final class QuitAdditionsTests: XCTestCase {
    /// A small text file.
    private let file: IncomingFile = IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))

    /// A model with a new compose window.
    ///
    /// - Parameter subject: The subject typed in it, if any.
    /// - Returns: The fake, the model and the window's editor.
    private func makeEditor(subject: String? = nil) async throws -> (FakeMailService, AppModel, ComposeModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.compose)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        if let subject {
            editor.setSubject(subject)
        }
        return (service, model, editor)
    }

    /// Run some work a little later, while a quit waits.
    ///
    /// - Parameter work: The work.
    private func later(_ work: @escaping @MainActor () async -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            await work()
        }
    }

    /// The names of the files a draft is saved with.
    ///
    /// - Parameters:
    ///   - editor: The draft's editor.
    ///   - service: The fake.
    /// - Returns: The names; `nil` when it is not saved.
    private func savedFiles(_ editor: ComposeModel, _ service: FakeMailService) -> [String]? {
        editor.savedDraftID.flatMap { service.savedDraft($0) }.map { $0.attachments.map(\.filename) }
    }

    /// A slow file is saved with the draft, whether the draft has a subject or nothing else at all.
    func testASlowFileIsWaitedFor() async throws {
        for subject in ["With a file", nil] {
            let (service, model, editor) = try await makeEditor(subject: subject)
            editor.beginAddition()
            later {
                editor.attach([self.file])
                editor.endAddition()
            }
            let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(prepared, .saved)
            XCTAssertEqual(savedFiles(editor, service), ["notes.txt"], subject ?? "blank")
        }
    }

    /// A window closed while its file is still read: the quit waits for the
    /// file, also when the draft holds nothing else, and it is saved.
    func testAWindowClosedWhileAFileIsRead() async throws {
        for subject in ["With a file", nil] {
            let (service, model, editor) = try await makeEditor(subject: subject)
            editor.beginAddition()
            await model.compose.closeWindow(editor)
            later {
                editor.attach([self.file])
                editor.endAddition()
            }
            let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(prepared, .saved)
            XCTAssertEqual(savedFiles(editor, service), ["notes.txt"], subject ?? "blank")
            try await QuickReplyFixtures.waitUntil { model.compose.models.isEmpty }
        }
    }

    /// Close an editor and do something while its closing save runs.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - isWindow: Whether it is a compose window, else a quick reply whose reader moves on.
    ///   - model: The app.
    ///   - service: The fake.
    ///   - work: What to do.
    private func close(
        _ editor: ComposeModel, isWindow: Bool, in model: AppModel, _ service: FakeMailService,
        during work: @escaping @MainActor () async -> Void
    ) async throws {
        service.saveDelay = 0.25
        let working: Task<Void, Never> = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(75))
            XCTAssertNil(editor.savedDraftID, "the save still runs")
            await work()
        }
        if isWindow {
            await model.compose.closeWindow(editor)
        } else {
            model.reader.clear()
            await editor.closeFinished()
        }
        await working.value
        service.saveDelay = 0
    }

    /// An editor with some text and a file on its way, in a window or in a quick reply's box.
    ///
    /// - Parameter isWindow: Whether it is a window.
    /// - Returns: The fake, the model and the editor.
    private func makeAdding(isWindow: Bool) async throws -> (FakeMailService, AppModel, ComposeModel) {
        let (service, model, window) = try await makeEditor(subject: isWindow ? "With a file" : nil)
        _ = model.compose.takePendingOpen()
        guard !isWindow else {
            window.beginAddition()
            return (service, model, window)
        }
        await model.perform(.reply)
        let editor: ComposeModel = try XCTUnwrap(model.reader.quickReply).compose
        editor.setMarkdown("With a file")
        editor.beginAddition()
        return (service, model, editor)
    }

    /// A file that is there while the closing save runs, too late for it: it
    /// is saved too, whether the app is asked to quit at once or not at all.
    func testAFileAddedDuringTheClosingSave() async throws {
        for (isWindow, quits) in [(true, true), (true, false), (false, true), (false, false)] {
            let name: String = "window: \(isWindow), quits: \(quits)"
            let (service, model, editor) = try await makeAdding(isWindow: isWindow)
            try await close(editor, isWindow: isWindow, in: model, service) {
                editor.attach([self.file])
                editor.endAddition()
            }
            if quits {
                let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
                XCTAssertEqual(prepared, .saved, name)
                XCTAssertEqual(savedFiles(editor, service), ["notes.txt"], name)
            }
            try await QuickReplyFixtures.waitUntil { self.savedFiles(editor, service) == ["notes.txt"] }
            try await QuickReplyFixtures.waitUntil { model.compose.model(for: editor.id) == nil }
            XCTAssertEqual(model.compose.pendingOpen, [], name)
        }
    }

    /// A file that cannot be read while the closing save runs: the window
    /// opens again, and a quit asked for before that asks about the draft.
    func testAFailureDuringTheClosingSave() async throws {
        for isWindow in [true, false] {
            let (service, model, editor) = try await makeAdding(isWindow: isWindow)
            try await close(editor, isWindow: isWindow, in: model, service) {
                editor.additionFailed("Could not read the file")
                editor.endAddition()
            }
            let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(prepared, .failed([editor.id]), "window: \(isWindow)")
            try await QuickReplyFixtures.waitUntil { model.compose.pendingOpen == [editor.id] }
            XCTAssertEqual(editor.unsavedReason(since: 0), "Could not read the file.")

            // The user saw it.
            model.showUnsaved([editor.id])
            _ = model.compose.takePendingOpen()
            let next: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(next, .saved, "window: \(isWindow)")
        }
    }

    /// The same when the file is not there in time: the window opens again
    /// and the next quit saves the file.
    func testAClosedWindowWhoseFileTakesTooLong() async throws {
        let (service, model, editor) = try await makeEditor()
        _ = model.compose.takePendingOpen()
        editor.beginAddition()
        await model.compose.closeWindow(editor)
        XCTAssertEqual(model.compose.takePendingOpen(), [], "it stays closed while the file is read")
        let late: QuitPreparation = await model.prepareForQuit(timeout: .milliseconds(200))
        XCTAssertEqual(late, .timedOut([editor.id]))
        model.showUnsaved([editor.id])
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        editor.attach([file])
        editor.endAddition()
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
        XCTAssertNotNil(model.compose.model(for: editor.id), "the window that opened again keeps its editor")
    }

    /// A template chosen just before the window closed: its text, which no
    /// editor inserts any more, is in the draft above the signature.
    func testAWindowClosedWhileATemplateIsInserted() async throws {
        let (service, model, editor) = try await makeEditor()
        let template: TemplateInfo = TemplateInfo(
            id: 1, name: "Thanks", subject: "Thank you", markdown: "Thanks for writing.", files: [])
        _ = editor.startInserting(template)
        await model.compose.closeWindow(editor)
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        let saved: DraftInfo = try XCTUnwrap(editor.savedDraftID.flatMap { service.savedDraft($0) })
        XCTAssertEqual(saved.subject, "Thank you")
        let text: Range<String.Index> = try XCTUnwrap(saved.markdown.range(of: "Thanks for writing."))
        let signature: Range<String.Index> = try XCTUnwrap(saved.markdown.range(of: "Gleb"))
        XCTAssertLessThan(text.lowerBound, signature.lowerBound)
    }

    /// Without a quit the file still reaches the draft of a closed window,
    /// and one that cannot be read opens the window again, which says why.
    func testAClosedWindowWithoutAQuit() async throws {
        let (service, model, editor) = try await makeEditor()
        _ = model.compose.takePendingOpen()
        editor.beginAddition()
        await model.compose.closeWindow(editor)
        editor.attach([file])
        editor.endAddition()
        try await QuickReplyFixtures.waitUntil { model.compose.models.isEmpty }
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])

        await model.perform(.compose)
        let failing: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        failing.beginAddition()
        await model.compose.closeWindow(failing)
        failing.additionFailed("Could not read the file")
        failing.endAddition()
        try await QuickReplyFixtures.waitUntil { model.compose.pendingOpen == [failing.id] }
        XCTAssertEqual(failing.attachmentNotice, "Could not read the file")
    }

    /// A quick reply left while its file is read is waited for in the same way.
    func testAQuickReplyLeftWhileAFileIsRead() async throws {
        let (service, model, _) = try await makeEditor()
        await model.perform(.reply)
        let editor: ComposeModel = try XCTUnwrap(model.reader.quickReply).compose
        editor.beginAddition()
        editor.beginClose()
        model.reader.clear()
        await editor.closeFinished()
        later {
            editor.attach([self.file])
            editor.endAddition()
        }
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
    }

    /// A file that cannot be read while the waiting mail is sent, in an open
    /// and in a closed window: the app stays, and the next quit goes through.
    func testAFailureBetweenTheSaves() async throws {
        for closes in [false, true] {
            let (_, model, editor) = try await makeEditor()
            _ = model.compose.takePendingOpen()
            let first: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(first, .saved)
            editor.beginAddition()
            if closes {
                await model.compose.closeWindow(editor)
            }
            await editor.attach(urls: [URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")])
            editor.endAddition()
            let second: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(second, .failed([editor.id]), "closes: \(closes)")
            model.showUnsaved([editor.id])
            XCTAssertNotNil(model.compose.model(for: editor.id))
            let next: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(next, .saved, "asked for by somebody who saw it")
        }
    }

    /// The same when the draft was thrown away meanwhile: nothing is left to decide.
    func testAFailureInADiscardedDraft() async throws {
        let (_, model, editor) = try await makeEditor()
        let first: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(first, .saved)
        editor.additionFailed("Could not read the file")
        await editor.discard()
        let second: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(second, .saved)
    }

    /// The same when the file is there before the quit; a blank window with nothing on its way is not saved.
    func testControls() async throws {
        let (service, model, editor) = try await makeEditor()
        let blank: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(blank, .saved)
        XCTAssertNil(editor.savedDraftID)
        editor.attach([file])
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
    }

    /// A file that is not there in time ends the quit; the text is saved
    /// already, and once the file is there the next quit goes through.
    func testAFileThatTakesTooLong() async throws {
        let (service, model, editor) = try await makeEditor(subject: "Large file")
        editor.beginAddition()
        let late: QuitPreparation = await model.prepareForQuit(timeout: .milliseconds(200))
        XCTAssertEqual(late, .timedOut([editor.id]))
        XCTAssertEqual(savedFiles(editor, service), [])
        editor.attach([file])
        editor.endAddition()
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
    }

    /// A file that cannot be read is said, the other one is kept, and the
    /// next quit, asked for by somebody who saw it, goes through.
    func testAFileThatCannotBeRead() async throws {
        let (service, model, editor) = try await makeEditor()
        editor.beginAddition()
        later {
            await editor.attach(urls: [URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")])
            XCTAssertNotNil(editor.attachmentNotice, "the window says why")
            try? await Task.sleep(for: .milliseconds(50))
            editor.attach([self.file])
            editor.endAddition()
        }
        let failed: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(failed, .failed([editor.id]))
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
        let again: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(again, .failed([editor.id]), "the same quit does not forget it")
        model.showUnsaved([editor.id])
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
    }

    /// An image (as a template's text) is in the draft once the editor inserted its reference.
    func testAnInsertionTheEditorHasNotMade() async throws {
        let (service, model, editor) = try await makeEditor()
        editor.insertInlineImage(IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3])))
        let insertion: EditorInsertion = try XCTUnwrap(editor.nextInsertion)
        later {
            editor.setMarkdown(insertion.text)
            editor.insertionHandled(insertion.id)
        }
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        let saved: DraftInfo = try XCTUnwrap(editor.savedDraftID.flatMap { service.savedDraft($0) })
        XCTAssertEqual(saved.markdown, insertion.text)
        XCTAssertEqual(saved.attachments.map(\.filename), ["photo.png"])
    }

    /// A message whose Send still waits for a file is queued before the quit goes on.
    func testASendThatWaitsForAFile() async throws {
        let (service, model, editor) = try await makeEditor(subject: "Sent with a file")
        editor.setAddresses(.to, "anna@example.com")
        editor.beginAddition()
        let sending: Task<Int64?, Never> = Task { await editor.send() }
        try await QuickReplyFixtures.waitUntil { editor.phase == .sending }
        later {
            editor.attach([self.file])
            editor.endAddition()
        }
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(try service.waitingOutbox().count, 1, "it is in the Outbox")
        let queued: Int64? = await sending.value
        XCTAssertNotNil(queued)
    }

    /// Queue the failure of a file being read, as its callback does: it runs
    /// after what is done now, and before the tasks that begins.
    ///
    /// - Parameter editor: The draft's editor.
    private func queueFailure(_ editor: ComposeModel) {
        Task { @MainActor in
            editor.additionFailed("Could not read the file")
            editor.endAddition()
        }
    }

    /// A file whose failure is queued already when the app is asked to quit:
    /// the user is asked, also about a draft that holds nothing else, in a window and in a quick reply.
    func testAFailureQueuedAtTheQuitRequest() async throws {
        for (subject, isReply) in [("With a file", false), (nil, false), (nil, true)] {
            let name: String = "\(subject ?? "blank"), reply: \(isReply)"
            let (_, model, window) = try await makeEditor(subject: subject)
            var editor: ComposeModel = window
            if isReply {
                await model.perform(.reply)
                editor = try XCTUnwrap(model.reader.quickReply).compose
            }
            editor.beginAddition()
            var quits: Int = 0
            let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
            queueFailure(editor)
            _ = quit.answer(.ordinary, isModal: false, work: model.quitWork(timeout: .seconds(3)))
            try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil || quits > 0 }
            XCTAssertEqual(quits, 0, name)
            XCTAssertEqual(model.quitQuestion.question?.reason, "Could not read the file.", name)
            model.quitQuestion.answer(.quitAnyway)
            try await QuickReplyFixtures.waitUntil { quits == 1 }
        }
    }

    /// A file whose failure is queued already when its window disappears, or
    /// a quick reply's conversation is left: the window opens again with the
    /// error, also when the draft holds nothing else.
    func testAFailureQueuedAtTheClose() async throws {
        for (text, isReply) in [("With a file", false), (nil, false), ("With a file", true), (nil, true)] {
            let name: String = "\(text ?? "blank"), reply: \(isReply)"
            let (_, model, window) = try await makeEditor(subject: isReply ? nil : text)
            _ = model.compose.takePendingOpen()
            var editor: ComposeModel = window
            if isReply {
                await model.perform(.reply)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                editor = quick.compose
                if let text {
                    quick.setUserText(text)
                }
            }
            editor.beginAddition()
            queueFailure(editor)
            if isReply {
                model.reader.clear()
            } else {
                model.compose.beginClosingWindow(editor)
            }
            try await QuickReplyFixtures.waitUntil { model.compose.pendingOpen == [editor.id] }
            XCTAssertNotNil(model.compose.model(for: editor.id), name)
            XCTAssertEqual(editor.attachmentNotice, "Could not read the file", name)
        }
    }

    /// Let files being read fail, and after them one arrive, as their callbacks do.
    ///
    /// - Parameters:
    ///   - names: The files that cannot be read.
    ///   - editor: The draft's editor, which waits for all of them.
    private func queueFailures(_ names: [String], thenAFileIn editor: ComposeModel) {
        Task { @MainActor in
            for name in names {
                editor.additionFailed("Could not read the file: \(name) is gone")
                editor.endAddition()
            }
            editor.attach([self.file])
            editor.endAddition()
        }
    }

    /// A file that arrives after others could not be read does not hide
    /// that: the window that opens again and the question of a quit name each of them.
    func testAnotherFileDoesNotHideAFailure() async throws {
        for names in [["missing.txt"], ["missing.txt", "lost.txt"]] {
            let lines: [String] = names.map { "Could not read the file: \($0) is gone" }
            for quits in [false, true] {
                let name: String = "\(names), quits: \(quits)"
                let (service, model, editor) = try await makeEditor()
                _ = model.compose.takePendingOpen()
                for _ in 0...names.count {
                    editor.beginAddition()
                }
                queueFailures(names, thenAFileIn: editor)
                if quits {
                    var quit: Bool = false
                    let coordinator: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quit = true })
                    _ = coordinator.answer(.ordinary, isModal: false, work: model.quitWork(timeout: .seconds(3)))
                    try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil || quit }
                    XCTAssertEqual(
                        model.quitQuestion.question?.reason, lines.map { $0 + "." }.joined(separator: "\n"), name)
                    model.quitQuestion.answer(.cancel)
                } else {
                    model.compose.beginClosingWindow(editor)
                }
                try await QuickReplyFixtures.waitUntil { model.compose.pendingOpen == [editor.id] }
                XCTAssertEqual(editor.attachmentNotice, lines.joined(separator: "\n"), name)
                XCTAssertEqual(editor.draft.attachments.map(\.filename), ["notes.txt"], name)
                XCTAssertEqual(savedFiles(editor, service), ["notes.txt"], name)
            }
        }
    }

    /// In an open window the line stays while files chosen with that one
    /// arrive, and goes when the user adds or removes something after it.
    func testTheLineGoesWhenTheUserGoesOn() async throws {
        for removes in [false, true] {
            let (_, _, editor) = try await makeEditor()
            editor.beginAddition()
            editor.beginAddition()
            editor.additionFailed("Could not read the file")
            editor.endAddition()
            editor.attach([file])
            editor.endAddition()
            XCTAssertEqual(editor.attachmentNotice, "Could not read the file")
            if removes {
                editor.removeAttachment(try XCTUnwrap(editor.draft.attachments.first).id)
            } else {
                editor.beginAddition()
                editor.attach([file])
                editor.endAddition()
            }
            XCTAssertNil(editor.attachmentNotice, "removes: \(removes)")
        }
    }

    /// The same for a quick reply's box, whose line is the app's notice.
    func testTheNoticeOfAQuickReplyStays() async throws {
        let (_, model, _) = try await makeEditor()
        await model.perform(.reply)
        let editor: ComposeModel = try XCTUnwrap(model.reader.quickReply).compose
        editor.beginAddition()
        editor.beginAddition()
        editor.additionFailed("Could not read the file")
        editor.endAddition()
        editor.attach([file])
        editor.endAddition()
        XCTAssertEqual(model.notice, "Could not read the file")
        editor.beginAddition()
        editor.attach([file])
        editor.endAddition()
        XCTAssertNil(model.notice)
    }

    /// The closing save of a draft that has an older saved version fails, and
    /// so does a file, before, during or after that save: the window opens again with
    /// the unsaved text, the save's error in the bottom bar and the file's
    /// in the title bar. Both are in the question of a quit.
    func testAFailedSaveAndAFailedFile() async throws {
        for moment in ["before", "during", "after"] {
            for isSaved in [true, false] {
                let name: String = "\(moment), saved before: \(isSaved)"
                let (service, model, editor) = try await makeEditor(subject: "Original")
                _ = model.compose.takePendingOpen()
                if isSaved {
                    await editor.saveNow()
                }
                editor.setSubject("Changed")
                service.failSave(with: RimuError.Storage(message: "database or disk is full"))
                editor.beginAddition()
                switch moment {
                case "before":
                    queueFailure(editor)
                    await model.compose.closeWindow(editor)
                case "during":
                    service.saveDelay = 0.1
                    let closing: Task<Void, Never> = model.compose.beginClosingWindow(editor)
                    try await Task.sleep(for: .milliseconds(30))
                    queueFailure(editor)
                    await closing.value
                default:
                    await model.compose.closeWindow(editor)
                    queueFailure(editor)
                }
                try await QuickReplyFixtures.waitUntil {
                    model.compose.pendingOpen == [editor.id] && editor.attachmentNotice != nil
                }
                XCTAssertFalse(model.compose.isKept(editor.id), name)
                XCTAssertEqual(editor.draft.subject, "Changed", name)
                XCTAssertEqual(editor.savedDraftID.flatMap { service.savedDraft($0) }?.subject, isSaved ? "Original" : nil, name)
                XCTAssertNotNil(ComposeBottomBar.errorText(sendError: editor.sendError, saveError: editor.saveError), name)
                XCTAssertEqual(
                    ComposeTitleBar.statusText(
                        sendError: editor.sendError, saveError: editor.saveError, attachmentNotice: editor.attachmentNotice,
                        savedText: editor.savedText, isZen: false), "Could not read the file", name)
                XCTAssertEqual(
                    editor.unsavedReason(since: 0), "Not enough disk space.\nCould not read the file.", name)

                // Once there is room the draft is saved, and nothing is asked.
                _ = model.compose.takePendingOpen()
                service.failSave(with: nil)
                await model.compose.closeWindow(editor)
                XCTAssertTrue(model.compose.models.isEmpty, name)
                XCTAssertEqual(editor.savedDraftID.flatMap { service.savedDraft($0) }?.subject, "Changed", name)
            }
        }
    }

    /// A failed closing save alone, of a draft with an older saved version:
    /// opening the draft from Drafts shows the unsaved text with the error. A
    /// file that arrives after it is written with that text once there is room.
    func testAFailedSaveOfASavedDraft() async throws {
        for arrives in [false, true] {
            let (service, model, editor) = try await makeEditor(subject: "Original")
            _ = model.compose.takePendingOpen()
            await editor.saveNow()
            let draftID: Int64 = try XCTUnwrap(editor.savedDraftID)
            editor.setSubject("Changed")
            service.failSave(with: CocoaError(.fileWriteOutOfSpace))
            if arrives {
                editor.beginAddition()
            }
            await model.compose.closeWindow(editor)
            XCTAssertTrue(model.compose.isKept(editor.id))
            XCTAssertEqual(service.savedDraft(draftID)?.subject, "Original")
            if arrives {
                service.failSave(with: nil)
                editor.attach([file])
                editor.endAddition()
                try await QuickReplyFixtures.waitUntil { model.compose.models.isEmpty }
                XCTAssertEqual(service.savedDraft(draftID)?.subject, "Changed")
                XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
                continue
            }
            await model.openSavedDraft(draftID)
            XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
            XCTAssertEqual(editor.draft.subject, "Changed")
            XCTAssertNotNil(ComposeBottomBar.errorText(sendError: editor.sendError, saveError: editor.saveError))
        }
    }

    /// A quick reply that was left and is saved nowhere gets a window when that save fails.
    func testAQuickReplyThatIsSavedNowhere() async throws {
        for fails in [false, true] {
            let (service, model, _) = try await makeEditor()
            _ = model.compose.takePendingOpen()
            await model.perform(.reply)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("Almost lost")
            service.failSave(with: CocoaError(.fileWriteOutOfSpace))
            if fails {
                quick.compose.beginAddition()
                queueFailure(quick.compose)
            }
            model.reader.clear()
            try await QuickReplyFixtures.waitUntil { model.compose.pendingOpen == [quick.compose.id] }
            XCTAssertTrue(quick.compose.draft.markdown.contains("Almost lost"))
            XCTAssertNotNil(quick.compose.saveError)
            XCTAssertEqual(quick.compose.attachmentNotice, fails ? "Could not read the file" : nil)
        }
    }
}
