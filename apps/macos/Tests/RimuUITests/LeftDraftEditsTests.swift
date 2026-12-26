import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A draft without an account in its window: what becomes of the user's edits
/// there, made field by field as they type, when the window closes and when
/// the app ends.
@MainActor
final class LeftDraftEditsTests: XCTestCase {
    /// How the user leaves the draft.
    private enum Way: CaseIterable {
        /// Closes the window, then quits.
        case closes
        /// Quits with the window open.
        case quits
        /// The edit is saved by itself first, then the window closes.
        case waitsAndCloses
        /// The edit is saved by itself first, then the app quits.
        case waitsAndQuits
    }

    /// Something the user can leave in the draft.
    private enum Content: CaseIterable {
        case to, cc, bcc, subject, text, file
    }

    /// Start the app on a store that has one draft without an account.
    ///
    /// - Parameters:
    ///   - draft: The draft.
    ///   - service: The store.
    /// - Returns: The app and the draft's editor.
    private func open(_ draft: DraftInfo, in service: FakeMailService) async throws -> (model: AppModel, editor: ComposeModel) {
        service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal")
        _ = try service.keepLeftDraft(draftId: nil, draft: draft)
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await model.loadInitialState()
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        return (model, editor)
    }

    /// A draft without an account.
    ///
    /// - Parameter contents: What it holds.
    /// - Returns: The draft.
    private func draft(with contents: [Content]) -> DraftInfo {
        var draft: ComposeDraft = ComposeDraft(accountID: 0)
        for content in contents {
            switch content {
            case .to:
                draft.to = "anna@example.com"
            case .cc:
                draft.cc = "bob@example.com"
            case .bcc:
                draft.bcc = "carl@example.com"
            case .subject:
                draft.subject = "Lunch"
            case .text:
                draft.markdown = "before"
            case .file:
                draft.attachments = [
                    ComposeAttachment(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))
                ]
            }
        }
        return draft.info()
    }

    /// Empty one field, as the user does it.
    ///
    /// - Parameters:
    ///   - content: What the field holds.
    ///   - editor: The editor.
    private func empty(_ content: Content, in editor: ComposeModel) {
        switch content {
        case .to:
            editor.setAddresses(.to, "")
        case .cc:
            editor.setAddresses(.cc, "")
        case .bcc:
            editor.setAddresses(.bcc, "")
        case .subject:
            editor.setSubject("")
        case .text:
            editor.setMarkdown("")
        case .file:
            editor.draft.attachments.map(\.id).forEach(editor.removeAttachment)
        }
    }

    /// Leave the draft and end the app.
    ///
    /// - Parameters:
    ///   - way: How.
    ///   - editor: The editor.
    ///   - model: The app.
    /// - Returns: How the quit's saves ended.
    private func leave(_ editor: ComposeModel, _ way: Way, in model: AppModel) async -> QuitPreparation {
        switch way {
        case .closes:
            await model.compose.closeWindow(editor)
        case .quits:
            break
        case .waitsAndCloses:
            await editor.saveNow()
            await model.compose.closeWindow(editor)
        case .waitsAndQuits:
            await editor.saveNow()
        }
        return await model.prepareForQuit(timeout: .seconds(5))
    }

    /// The drafts the next start opens.
    ///
    /// - Parameter service: The store.
    /// - Returns: What their editors hold.
    private func reopened(_ service: FakeMailService) async -> [ComposeDraft] {
        let next: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await next.loadInitialState()
        return next.compose.models.values.map(\.draft)
    }

    /// A draft the user emptied is gone, whichever way they leave it.
    func testADraftEmptiedInItsFieldsIsForgotten() async throws {
        for way in Way.allCases {
            for contents in [[Content.text], Content.allCases] {
                let service: FakeMailService = FakeMailService()
                let (model, editor) = try await open(draft(with: contents), in: service)
                for content in contents {
                    empty(content, in: editor)
                }
                let quit: QuitPreparation = await leave(editor, way, in: model)
                XCTAssertEqual(quit, .saved, "\(way), \(contents)")
                XCTAssertEqual(try service.leftDrafts().count, 0, "\(way), \(contents)")
                let opened: [ComposeDraft] = await reopened(service)
                XCTAssertEqual(opened, [], "\(way), \(contents)")
            }
        }
    }

    /// An account chosen for it before makes no difference: no blank draft is saved there.
    func testAnEmptiedDraftIsNotSavedInAChosenAccount() async throws {
        for way in Way.allCases {
            let service: FakeMailService = FakeMailService()
            let (model, editor) = try await open(draft(with: [.text]), in: service)
            editor.chooseFrom(accountID: 2, email: "personal@example.com")
            editor.setMarkdown(" \n")
            let quit: QuitPreparation = await leave(editor, way, in: model)
            XCTAssertEqual(quit, .saved, "\(way)")
            XCTAssertEqual(try service.leftDrafts().count, 0, "\(way)")
            XCTAssertEqual(try service.drafts().count, 0, "\(way)")
        }
    }

    /// Any one thing the user left in it is enough to keep it.
    func testADraftWithOneThingLeftStays() async throws {
        for way in Way.allCases {
            for kept in Content.allCases {
                let service: FakeMailService = FakeMailService()
                let (model, editor) = try await open(draft(with: Content.allCases), in: service)
                for content in Content.allCases where content != kept {
                    empty(content, in: editor)
                }
                let quit: QuitPreparation = await leave(editor, way, in: model)
                XCTAssertEqual(quit, .saved, "\(way), \(kept)")
                let left: ComposeDraft = ComposeDraft(info: draft(with: [kept]))
                let opened: [ComposeDraft] = await reopened(service)
                XCTAssertEqual(opened.count, 1, "\(way), \(kept)")
                XCTAssertEqual(opened.first?.to, left.to, "\(way), \(kept)")
                XCTAssertEqual(opened.first?.cc, left.cc, "\(way), \(kept)")
                XCTAssertEqual(opened.first?.bcc, left.bcc, "\(way), \(kept)")
                XCTAssertEqual(opened.first?.subject, left.subject, "\(way), \(kept)")
                XCTAssertEqual(opened.first?.markdown, left.markdown, "\(way), \(kept)")
                XCTAssertEqual(opened.first?.attachments.map(\.filename), left.attachments.map(\.filename), "\(way), \(kept)")
            }
        }
    }

    /// Start a save and hold it in the core, empty the text, leave the
    /// editor and let the save end only then.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - service: The store.
    ///   - model: The app.
    ///   - point: Whether the save is held before or after it stored the text.
    ///   - closes: Whether the window is closed before the quit.
    ///   - startsByLeaving: Whether the held save is that of the close or
    ///     quit itself, and not an autosave before it.
    /// - Returns: How the quit's saves ended.
    private func emptyWhileSaving(
        _ editor: ComposeModel, _ service: FakeMailService, _ model: AppModel, _ point: FakeMailService.HoldPoint,
        closes: Bool, startsByLeaving: Bool
    ) async throws -> QuitPreparation {
        service.hold("saveDraft", point)
        let leave: @MainActor () -> Task<QuitPreparation, Never> = {
            let closing: Task<Void, Never>? = closes ? model.compose.beginClosingWindow(editor) : nil
            return Task { @MainActor in
                await closing?.value
                return await model.prepareForQuit(timeout: .seconds(5))
            }
        }
        let quit: Task<QuitPreparation, Never>
        if startsByLeaving {
            quit = leave()
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            editor.setMarkdown("")
        } else {
            let saving: Task<Void, Never> = Task { await editor.saveNow() }
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            editor.setMarkdown("")
            quit = leave()
            // Long enough for a leaving that does not wait to be over.
            try await Task.sleep(for: .milliseconds(30))
            service.letGo()
            await saving.value
        }
        service.letGo()
        return await quit.value
    }

    /// Text deleted while a save of it is still running is gone, whichever
    /// save that is, and whether the draft had an id before or gets it from that save.
    func testADraftEmptiedDuringASaveIsForgotten() async throws {
        for hasID in [true, false] {
            for choosesAccount in hasID ? [false, true] : [false] {
                for point in [FakeMailService.HoldPoint.before, .after] {
                    for closes in [true, false] {
                        for startsByLeaving in [true, false] {
                            let name: String =
                                "id: \(hasID), account: \(choosesAccount), \(point), closes: \(closes), by leaving: \(startsByLeaving)"
                            let service: FakeMailService = FakeMailService()
                            let app: (model: AppModel, editor: ComposeModel) = try await open(draft(with: [.text]), in: service)
                            let model: AppModel = app.model
                            var editor: ComposeModel = app.editor
                            if !hasID {
                                await editor.discard()
                                editor = model.makeComposeModel(ComposeDraft(accountID: 0), focus: .body)
                                model.compose.open(editor)
                                _ = model.compose.takePendingOpen()
                            }
                            if choosesAccount {
                                editor.chooseFrom(accountID: 2, email: "personal@example.com")
                            }
                            editor.setMarkdown("after")
                            let quit: QuitPreparation = try await emptyWhileSaving(
                                editor, service, model, point, closes: closes, startsByLeaving: startsByLeaving)
                            XCTAssertEqual(quit, .saved, name)
                            XCTAssertEqual(try service.leftDrafts().map(\.draft.markdown), [], name)
                            XCTAssertEqual(try service.drafts().count, 0, name)
                            let opened: [ComposeDraft] = await reopened(service)
                            XCTAssertEqual(opened, [], name)
                        }
                    }
                }
            }
        }
    }

    /// What is typed during a held save, or after an emptying, is kept.
    func testTextTypedDuringASaveStays() async throws {
        let service: FakeMailService = FakeMailService()
        let (model, editor) = try await open(draft(with: [.text]), in: service)
        editor.setMarkdown("after")
        service.hold("saveDraft", .before)
        let quit: Task<QuitPreparation, Never> = Task { await model.prepareForQuit(timeout: .seconds(5)) }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        editor.setMarkdown("")
        editor.setMarkdown("last")
        service.letGo()
        let ended: QuitPreparation = await quit.value
        XCTAssertEqual(ended, .saved)
        XCTAssertEqual(try service.leftDrafts().map(\.draft.markdown), ["last"])
    }

    /// An emptied draft that cannot be deleted says so in its window, which stays.
    func testAnEmptiedDraftThatCannotBeDeletedStaysOpen() async throws {
        let service: FakeMailService = FakeMailService()
        let (model, editor) = try await open(draft(with: [.text]), in: service)
        service.failDelete(with: RimuError.Storage(message: "disk full"))
        editor.setMarkdown("")
        await model.compose.closeWindow(editor)
        XCTAssertEqual(editor.saveError, "Could not delete the draft: disk full")
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        XCTAssertEqual(try service.leftDrafts().count, 1)
    }

    /// While its stored text cannot be deleted, an emptied draft is no more
    /// saved than one that could not be written: the quit is not ready, also
    /// after the window was closed or Trash was tried. Once the deletion works, nothing is left.
    func testAnEmptiedDraftThatCannotBeDeletedKeepsTheAppOpen() async throws {
        for before in ["quits", "closes", "trashes"] {
            let service: FakeMailService = FakeMailService()
            let (model, editor) = try await open(draft(with: [.text]), in: service)
            service.failDelete(with: RimuError.Storage(message: "disk full"))
            editor.setMarkdown("")
            switch before {
            case "closes":
                await model.compose.closeWindow(editor)
            case "trashes":
                await editor.discard()
            default:
                break
            }
            for _ in 0..<2 {
                let failed: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
                XCTAssertEqual(failed, .failed([editor.id]), before)
                XCTAssertEqual(editor.saveError, "Could not delete the draft: disk full", before)
                XCTAssertTrue(model.hasUnsavedAtQuit(without: [:]), before)
            }
            XCTAssertEqual(try service.leftDrafts().map(\.draft.markdown), ["before"], before)
            service.failDelete(with: nil)
            let saved: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
            XCTAssertEqual(saved, .saved, before)
            XCTAssertNil(editor.saveError, before)
            let opened: [ComposeDraft] = await reopened(service)
            XCTAssertEqual(opened, [], before)
        }
    }

    /// The quit asks about it like about any draft that is not saved: Try
    /// Again deletes it, Quit Anyway leaves the old text for the next start,
    /// and Cancel shows the window with the error.
    func testTheQuitAsksAboutAnEmptiedDraftThatCannotBeDeleted() async throws {
        for answer in QuitAnswer.allCases {
            let service: FakeMailService = FakeMailService()
            let (model, editor) = try await open(draft(with: [.text]), in: service)
            service.failDelete(with: RimuError.Storage(message: "database or disk is full"))
            editor.setMarkdown("")
            var quits: Int = 0
            let quit: QuitCoordinator = QuitCoordinator(allowTermination: {}, quitAgain: { quits += 1 })
            XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: model.quitWork(timeout: .seconds(5))), .terminateCancel)
            try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
            XCTAssertEqual(model.quitQuestion.question?.reason, "Not enough disk space.", "\(answer)")
            service.failDelete(with: answer == .tryAgain ? nil : RimuError.Storage(message: "database or disk is full"))
            model.quitQuestion.answer(answer)
            switch answer {
            case .quitAnyway, .tryAgain:
                try await QuickReplyFixtures.waitUntil { quits == 1 }
            case .cancel:
                try await QuickReplyFixtures.waitUntil { !model.compose.pendingOpen.isEmpty }
                XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
                XCTAssertNotNil(editor.saveError)
                XCTAssertEqual(quits, 0)
            }
            XCTAssertNil(model.quitQuestion.question, "\(answer)")
            XCTAssertEqual(
                try service.leftDrafts().map(\.draft.markdown), answer == .tryAgain ? [] : ["before"], "\(answer)")
        }
    }
}
