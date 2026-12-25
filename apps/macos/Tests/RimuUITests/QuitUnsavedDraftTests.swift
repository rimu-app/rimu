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
        XCTAssertNotNil(service.observer, "live updates go on")
        service.failSave(with: nil)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateCancel)
        try await QuickReplyFixtures.waitUntil { quits == 1 }
        XCTAssertNil(service.observer)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work), .terminateNow)
    }
}
