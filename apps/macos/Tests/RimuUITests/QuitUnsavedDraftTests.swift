import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Drafts that cannot be saved when the app is asked to quit: the quit is
/// not ready, the app goes on working, and the drafts are shown.
@MainActor
final class QuitUnsavedDraftTests: XCTestCase {
    /// How often the main window was asked for.
    private var mainWindowShown: Int = 0

    /// A model over a fake with one account, the Inbox (the conversation 1, 2, 3, then 4) shown.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addMessages([4], to: 10, read: true)
        let environment: AppEnvironment = AppEnvironment(
            preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(), isAppActive: { false },
            activateApp: {}, showMainWindow: { [weak self] in self?.mainWindowShown += 1 })
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            autosaveDelay: .seconds(3600),
            environment: environment)
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, model)
    }

    /// Open a compose window with a subject.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - model: The app.
    /// - Returns: Its editor.
    private func compose(_ subject: String, in model: AppModel) async throws -> ComposeModel {
        let before: Set<UUID> = Set(model.compose.models.keys)
        await model.perform(.compose)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first { !before.contains($0.id) })
        editor.setSubject(subject)
        _ = model.compose.takePendingOpen()
        return editor
    }

    /// A failed write is told from a finished one, stops nothing, shows the
    /// window with its error, and the next quit saves the draft.
    func testAFailedSave() async throws {
        let (service, model) = await makeApp()
        let editor: ComposeModel = try await compose("Unsaved", in: model)
        service.failSave(with: CocoaError(.fileWriteOutOfSpace))

        let failed: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))

        XCTAssertEqual(failed, .failed([editor.id]))
        XCTAssertNotNil(editor.saveError)
        XCTAssertNil(editor.savedDraftID)
        XCTAssertEqual(editor.draft.subject, "Unsaved", "the text can still be copied")
        XCTAssertFalse(service.calls.contains("sendNow"))

        model.showUnsaved([editor.id])
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        XCTAssertEqual(mainWindowShown, 1, "it opens the other windows")

        service.failSave(with: nil)
        let saved: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(saved, .saved)
        XCTAssertEqual(service.savedDraft(try XCTUnwrap(editor.savedDraftID))?.subject, "Unsaved")
        XCTAssertNil(editor.saveError)
    }

    /// Discarding the draft is a way out, also when its saved draft cannot be deleted.
    func testDiscardingIsAWayOut() async throws {
        let (service, model) = await makeApp()
        let new: ComposeModel = try await compose("Never saved", in: model)
        let old: ComposeModel = try await compose("Saved once", in: model)
        await old.saveNow()
        old.setSubject("Changed since")
        service.failSave(with: CocoaError(.fileWriteOutOfSpace))
        service.failDelete(with: CocoaError(.fileWriteOutOfSpace))
        guard case .failed(let unsaved) = await model.prepareForQuit(timeout: .seconds(5)) else {
            return XCTFail("both saves fail")
        }
        XCTAssertEqual(Set(unsaved), [new.id, old.id])
        await new.discard()
        await old.discard()
        XCTAssertFalse(old.isDiscarded, "the store refuses that as well")
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(prepared, .saved)
    }

    /// One window's failure does not keep another draft from being saved, and only the failed one is shown.
    func testMixedOutcomes() async throws {
        let (service, model) = await makeApp()
        let first: ComposeModel = try await compose("One", in: model)
        await first.saveNow()
        let second: ComposeModel = try await compose("Two", in: model)
        service.failSave(with: CocoaError(.fileWriteOutOfSpace))
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(prepared, .failed([second.id]), "the first is saved already")
        XCTAssertEqual(
            QuitPreparation.of([(first.id, .timedOut), (second.id, .failed)]), .failed([second.id, first.id]),
            "failures come first")
        XCTAssertEqual(QuitPreparation.of([(first.id, .timedOut), (second.id, .saved)]), .timedOut([first.id]))
        XCTAssertEqual(QuitPreparation.of([]), .saved)
    }

    /// A quick reply that cannot be saved is shown in its box, in the
    /// mailbox tab, with the toast that has Retry.
    func testAQuickReply() async throws {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Almost lost")
        service.failSave(with: CocoaError(.fileWriteOutOfSpace))
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(prepared, .failed([quick.compose.id]))
        XCTAssertEqual(model.errorToast, .draftNotSaved)
        await model.openInNewTab(4)
        XCTAssertNotNil(model.tabs.active)
        model.showUnsaved([quick.compose.id])
        XCTAssertNil(model.tabs.active, "the tab with the box is in front")
        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(model.compose.takePendingOpen(), [])
        XCTAssertEqual(mainWindowShown, 1)
    }

    /// A box the reader left just before the quit is not lost with its failed save: it gets a window.
    func testAQuickReplyThatWasLeft() async throws {
        let (service, model) = await makeApp()
        await model.open(1)
        await model.perform(.reply)
        let editor: UUID = try XCTUnwrap(model.reader.quickReply).compose.id
        model.reader.quickReply?.setUserText("Almost lost")
        service.failSave(with: CocoaError(.fileWriteOutOfSpace))
        service.saveDelay = 0.1
        await model.open(4)
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(prepared, .failed([editor]))
        model.showUnsaved([editor])
        XCTAssertEqual(model.compose.takePendingOpen(), [editor])
        XCTAssertTrue(try XCTUnwrap(model.compose.model(for: editor)).draft.markdown.contains("Almost lost"))
    }

    /// The question's words: the subject and the reason, in the app's own words for a full disk.
    func testTheWording() async throws {
        let question: QuitQuestion = QuitQuestion(subject: "Q1 roadmap review", reason: "Not enough disk space.")
        XCTAssertEqual(question.title, "“Q1 roadmap review” isn't saved")
        XCTAssertEqual(QuitQuestion(subject: "", reason: "").title, "(no subject) isn't saved")
        let (service, model) = await makeApp()
        let editor: ComposeModel = try await compose("Unsaved", in: model)
        for (message, reason) in [
            ("database error: database or disk is full", "Not enough disk space."),
            ("I/O error on drafts/1: No space left on device (os error 28)", "Not enough disk space."),
            ("database error: database is locked", "Database error: database is locked."),
        ] {
            service.failSave(with: RimuError.Storage(message: message))
            _ = await model.prepareForQuit(timeout: .seconds(5))
            XCTAssertEqual(editor.unsavedReason, reason)
        }
        service.failSave(with: nil)
        let saved: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(saved, .saved)
        service.saveDelay = 0.3
        editor.setSubject("Changed")
        let late: QuitPreparation = await model.prepareForQuit(timeout: .milliseconds(20))
        XCTAssertEqual(late, .timedOut([editor.id]))
        XCTAssertEqual(editor.unsavedReason, "Saving took too long.")
        editor.beginAddition()
        XCTAssertEqual(editor.unsavedReason, "Still adding a file or a template.")
        editor.additionFailed("Could not read the file: gone")
        XCTAssertEqual(editor.unsavedReason, "Could not read the file: gone.")
        editor.endAddition()
    }

    /// Return tries again, Esc cancels, the arrows go on.
    func testTheKeys() async throws {
        for (key, expected) in [(PaletteKey.run, QuitAnswer.tryAgain), (.close, .cancel)] {
            let question: QuitQuestionModel = QuitQuestionModel()
            let answer: Task<QuitAnswer, Never> = Task { await question.ask(QuitQuestion(subject: "A", reason: "B.")) }
            try await QuickReplyFixtures.waitUntil { question.question != nil }
            XCTAssertFalse(question.handleKey(.up))
            XCTAssertFalse(question.handleKey(.down))
            XCTAssertTrue(question.handleKey(key))
            let given: QuitAnswer = await answer.value
            XCTAssertEqual(given, expected)
            XCTAssertNil(question.question)
        }
    }

    /// The whole quit over the model: it asks about the draft over the main
    /// window, closing what is open there; Cancel shows the draft, and Try
    /// Again goes on once the save works.
    func testTheQuestionInTheApp() async throws {
        let (service, model) = await makeApp()
        let editor: ComposeModel = try await compose("Unsaved", in: model)
        service.failSave(with: RimuError.Storage(message: "database error: database or disk is full"))
        var quits: Int = 0
        let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
        let work: QuitWork = model.quitWork(timeout: .seconds(5))
        model.tabs.openMenu()
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        XCTAssertFalse(model.tabs.isMenuOpen)
        XCTAssertEqual(model.quitQuestion.question?.title, "“Unsaved” isn't saved")
        XCTAssertEqual(model.quitQuestion.question?.reason, "Not enough disk space.")
        XCTAssertEqual(model.compose.takePendingOpen(), [], "the draft is not shown before the answer")
        model.quitQuestion.answer(.cancel)
        try await QuickReplyFixtures.waitUntil { !model.compose.pendingOpen.isEmpty }
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        XCTAssertEqual(quits, 0)

        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        service.failSave(with: nil)
        model.quitQuestion.answer(.tryAgain)
        try await QuickReplyFixtures.waitUntil { quits == 1 }
        XCTAssertEqual(service.savedDraft(try XCTUnwrap(editor.savedDraftID))?.subject, "Unsaved")
    }

    /// Quit Anyway quits though the draft still cannot be saved.
    func testQuittingWithoutTheDraft() async throws {
        let (service, model) = await makeApp()
        let editor: ComposeModel = try await compose("Unsaved", in: model)
        service.failSave(with: RimuError.Storage(message: "database error: database or disk is full"))
        var quits: Int = 0
        let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: model.quitWork(timeout: .seconds(5))), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        model.quitQuestion.answer(.quitAnyway)
        try await QuickReplyFixtures.waitUntil { quits == 1 }
        XCTAssertNil(editor.savedDraftID)
    }

    /// Do something in the middle of the quit's stop step, which ends the
    /// reading of scans and waits for it.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - work: What to do.
    private func whileStopping(_ model: AppModel, _ work: @escaping @MainActor () -> Void) {
        model.scanTask?.cancel()
        model.scanTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            work()
        }
    }

    /// Quit Anyway is about what the draft held then: what is typed or
    /// added after it is saved, or asked about when that fails too.
    func testAnEditAfterQuitAnyway() async throws {
        for (adds, fails) in [(false, false), (true, false), (false, true)] {
            let name: String = "adds: \(adds), fails: \(fails)"
            let (service, model) = await makeApp()
            let editor: ComposeModel = try await compose("Unsaved", in: model)
            service.failSave(with: CocoaError(.fileWriteOutOfSpace))
            whileStopping(model) {
                if adds {
                    editor.beginAddition()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        editor.attach([IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))])
                        editor.endAddition()
                    }
                } else {
                    editor.setSubject("Typed late")
                }
            }
            var saved: [DraftInfo?] = []
            let quit: QuitCoordinator = QuitCoordinator(
                allowTermination: {}, quitAgain: { saved.append(editor.savedDraftID.flatMap { service.savedDraft($0) }) })
            XCTAssertEqual(
                quit.answer(.ordinary, isModal: false, work: model.quitWork(timeout: .seconds(5))), .terminateCancel)
            try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
            service.failSave(with: fails ? CocoaError(.fileWriteOutOfSpace) : nil)
            model.quitQuestion.answer(.quitAnyway)
            if fails {
                try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
                XCTAssertEqual(model.quitQuestion.question?.subject, "Typed late", name)
                XCTAssertEqual(saved.count, 0, name)
                model.quitQuestion.answer(.quitAnyway)
            }
            try await QuickReplyFixtures.waitUntil { !saved.isEmpty }
            XCTAssertNil(model.quitQuestion.question, name)
            XCTAssertEqual(saved.count, 1, name)
            XCTAssertEqual(saved[0]?.subject, fails ? nil : adds ? "Unsaved" : "Typed late", name)
            XCTAssertEqual(saved[0]?.attachments.map(\.filename), fails ? nil : adds ? ["notes.txt"] : [], name)
        }
    }

    /// Files of two drafts that could not be read: Try Again cannot read them
    /// again, so the question comes back, and the app quits only after a decision about each.
    func testTryAgainKeepsEveryFailedFile() async throws {
        let (_, model) = await makeApp()
        let first: ComposeModel = try await compose("First", in: model)
        let second: ComposeModel = try await compose("Second", in: model)
        first.beginAddition()
        second.beginAddition()
        var quits: Int = 0
        let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
        let work: QuitWork = model.quitWork(timeout: .seconds(5))
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        // The quit waits for the files by now.
        try await Task.sleep(for: .milliseconds(50))
        for editor in [first, second] {
            editor.additionFailed("Could not read the file")
            editor.endAddition()
        }
        var asked: [String] = []
        for answer in [QuitAnswer.tryAgain, .quitAnyway, .tryAgain, .quitAnyway] {
            try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil || quits > 0 }
            XCTAssertEqual(quits, 0)
            asked.append(model.quitQuestion.question?.subject ?? "")
            XCTAssertEqual(model.quitQuestion.question?.reason, "Could not read the file.")
            model.quitQuestion.answer(answer)
        }
        // The windows are asked about in no particular order.
        XCTAssertEqual(asked, asked.first == "First" ? ["First", "First", "Second", "Second"] : ["Second", "Second", "First", "First"])
        try await QuickReplyFixtures.waitUntil { quits == 1 }
    }

    /// Cancel shows both drafts, and the next quit, asked for by somebody who saw them, goes through.
    func testCancelAfterFailedFiles() async throws {
        let (_, model) = await makeApp()
        let first: ComposeModel = try await compose("First", in: model)
        let second: ComposeModel = try await compose("Second", in: model)
        first.beginAddition()
        second.beginAddition()
        var quits: Int = 0
        let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
        let work: QuitWork = model.quitWork(timeout: .seconds(5))
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        // The quit waits for the files by now.
        try await Task.sleep(for: .milliseconds(50))
        for editor in [first, second] {
            editor.additionFailed("Could not read the file")
            editor.endAddition()
        }
        try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        model.quitQuestion.answer(.cancel)
        try await QuickReplyFixtures.waitUntil { !model.compose.pendingOpen.isEmpty }
        XCTAssertEqual(Set(model.compose.takePendingOpen()), [first.id, second.id])
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { quits == 1 }
    }

    /// What is typed or added while the quit stops the services is saved before the app ends.
    func testAnEditWhileTheServicesStop() async throws {
        for adds in [false, true] {
            let (service, model) = await makeApp()
            await model.perform(.compose)
            let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            whileStopping(model) {
                if adds {
                    editor.beginAddition()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        editor.attach([IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))])
                        editor.endAddition()
                    }
                } else {
                    editor.setSubject("Typed late")
                }
            }
            var saved: [DraftInfo?] = []
            let quit: QuitCoordinator = QuitCoordinator(
                allowTermination: {}, quitAgain: { saved.append(editor.savedDraftID.flatMap { service.savedDraft($0) }) })
            XCTAssertEqual(
                quit.answer(.ordinary, isModal: false, work: model.quitWork(timeout: .seconds(5))), .terminateCancel)
            try await QuickReplyFixtures.waitUntil { !saved.isEmpty }
            XCTAssertEqual(saved.count, 1)
            XCTAssertEqual(saved[0]?.subject, adds ? "" : "Typed late")
            XCTAssertEqual(saved[0]?.attachments.map(\.filename), adds ? ["notes.txt"] : [])
            XCTAssertNil(service.observer)
        }
    }

    /// When that save fails the app stays, shows the draft and goes on with
    /// live updates and scans, and the next quit goes through.
    func testAFailedSaveWhileTheServicesStop() async throws {
        let (service, model) = await makeApp()
        await model.installObserver()
        await model.prepareLiveMail()
        XCTAssertEqual(service.pushing, [1])
        await model.perform(.compose)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        let recognizer: SystemTextRecognizer = model.scanRecognizer
        whileStopping(model) {
            editor.setSubject("Typed late")
            service.failSave(with: CocoaError(.fileWriteOutOfSpace))
        }
        var quits: Int = 0
        let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
        let work: QuitWork = model.quitWork(timeout: .seconds(5))
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        XCTAssertNil(service.observer)
        model.quitQuestion.answer(.cancel)
        XCTAssertEqual(quits, 0)
        XCTAssertNotNil(editor.saveError)
        try await QuickReplyFixtures.waitUntil { service.observer != nil && service.pushing == [1] }
        XCTAssertFalse(model.scanRecognizer === recognizer, "the stopped one reads nothing more")
        XCTAssertEqual(model.scanTask?.isCancelled, false)

        service.failSave(with: nil)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { quits == 1 }
        XCTAssertEqual(service.savedDraft(try XCTUnwrap(editor.savedDraftID))?.subject, "Typed late")
        XCTAssertNil(service.observer)
        XCTAssertEqual(service.pushing, [])
    }

    /// The whole quit over the model: refused while the draft is unsaved, with live updates going on, then let through.
    func testTheTerminationDecision() async throws {
        let (service, model) = await makeApp()
        _ = try await compose("Unsaved", in: model)
        service.failSave(with: CocoaError(.fileWriteOutOfSpace))
        await model.installObserver()
        var quits: Int = 0
        let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
        let work: QuitWork = model.quitWork(timeout: .seconds(5))
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { self.mainWindowShown == 1 }
        XCTAssertEqual(quits, 0)
        try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        XCTAssertNotNil(service.observer, "live updates go on")
        model.quitQuestion.answer(.cancel)
        try await QuickReplyFixtures.waitUntil { self.mainWindowShown == 2 }
        service.failSave(with: nil)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { quits == 1 }
        XCTAssertNil(service.observer)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateNow)
    }
}
