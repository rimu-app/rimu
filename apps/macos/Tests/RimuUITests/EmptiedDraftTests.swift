import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A saved reply or forward that holds nothing of the user's any more is
/// deleted when its box or window closes; one with any change of the user's
/// stays.
@MainActor
final class EmptiedDraftTests: XCTestCase {
    /// A quick reply typed and saved in the open conversation.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: The fake, the model, the quick reply and its saved draft's id.
    private func savedQuickReply(
        _ mode: QuickReplyMode = .reply
    ) async throws -> (FakeMailService, AppModel, QuickReplyModel, Int64) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(mode)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Thanks")
        await quick.compose.saveNow()
        return (service, model, quick, try XCTUnwrap(quick.compose.savedDraftID))
    }

    /// Typed, saved, then everything deleted: Esc deletes the saved draft
    /// without an undo offer, and the box can be written in again.
    func testEscapeDeletesAnEmptiedReply() async throws {
        for mode in QuickReplyMode.allCases {
            let (service, model, quick, draftID) = try await savedQuickReply(mode)
            quick.setUserText("")
            XCTAssertTrue(quick.compose.isEmptiedAnswer, "\(mode)")
            model.closeQuickReply()
            try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID == nil }
            XCTAssertNil(service.savedDraft(draftID), "\(mode)")
            XCTAssertFalse(quick.compose.isDiscarded, "\(mode): not a discard, nothing to undo")
            XCTAssertFalse(quick.hasDraft, "\(mode)")
            XCTAssertTrue(quick.isEditing, "\(mode)")

            quick.setUserText("Again")
            await quick.compose.saveNow()
            XCTAssertNotNil(quick.compose.savedDraftID, "\(mode): a new draft")
        }
    }

    /// Leaving the conversation deletes it too.
    func testLeavingTheConversationDeletesAnEmptiedReply() async throws {
        let (service, model, quick, draftID) = try await savedQuickReply()
        quick.setUserText("")
        model.reader.dropQuickReply()
        try await QuickReplyFixtures.waitUntil { quick.compose.savedDraftID == nil }
        XCTAssertNil(service.savedDraft(draftID))
    }

    /// A saved draft of an emptied reply that cannot be deleted keeps the app
    /// open, with the box open or left; once the deletion works it is gone.
    func testAnEmptiedReplyThatCannotBeDeletedKeepsTheAppOpen() async throws {
        for isLeft in [false, true] {
            let (service, model, quick, draftID) = try await savedQuickReply()
            service.failDelete(with: RimuError.Storage(message: "disk full"))
            quick.setUserText("")
            if isLeft {
                model.reader.dropQuickReply()
                await quick.compose.closeFinished()
            }
            let failed: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
            XCTAssertEqual(failed, .failed([quick.compose.id]), "left: \(isLeft)")
            XCTAssertEqual(quick.compose.saveError, "Could not delete the draft: disk full", "left: \(isLeft)")
            XCTAssertNotNil(service.savedDraft(draftID), "left: \(isLeft)")
            service.failDelete(with: nil)
            let saved: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
            XCTAssertEqual(saved, .saved, "left: \(isLeft)")
            XCTAssertNil(service.savedDraft(draftID), "left: \(isLeft)")
        }
    }

    /// A message emptied while its first save is still running leaves no
    /// saved draft, a reply or not: without that save there would be none.
    /// Text typed after that is kept.
    func testAMessageEmptiedDuringItsFirstSaveIsDeleted() async throws {
        for isReply in [true, false] {
            for closes in [true, false] {
                for typesAgain in [false, true] {
                    let name: String = "reply: \(isReply), closes: \(closes), types again: \(typesAgain)"
                    let service: FakeMailService = QuickReplyFixtures.makeService()
                    let model: AppModel = await QuickReplyFixtures.makeModel(service)
                    if isReply {
                        await model.reply(to: 1, all: false)
                    } else {
                        await model.perform(.compose)
                    }
                    let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
                    let start: String = editor.draft.markdown
                    editor.setMarkdown("Hello" + start)
                    service.hold("saveDraft", .after)
                    let saving: Task<Void, Never> = Task { await editor.saveNow() }
                    try await QuickReplyFixtures.waitUntil { service.isHolding }
                    editor.setMarkdown(start)
                    if typesAgain {
                        service.letGo()
                        await saving.value
                        editor.setMarkdown("Again" + start)
                        await editor.saveNow()
                    }
                    let leaving: Task<Void, Never> = Task {
                        if closes {
                            await model.compose.closeWindow(editor)
                        } else {
                            let quit: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
                            XCTAssertEqual(quit, .saved, name)
                        }
                    }
                    try await Task.sleep(for: .milliseconds(30))
                    service.letGo()
                    await saving.value
                    await leaving.value
                    XCTAssertEqual(service.savedDraftCount, typesAgain ? 1 : 0, name)
                    XCTAssertNil(editor.saveError, name)
                }
            }
        }
    }

    /// Sent after that all the same and taken back out of the Outbox, the
    /// message is the user's: it stays a draft.
    func testAMessageEmptiedDuringItsFirstSaveAndTakenBackStays() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.compose)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        let start: String = editor.draft.markdown
        editor.setMarkdown("Hello" + start)
        service.hold("saveDraft", .after)
        let saving: Task<Void, Never> = Task { await editor.saveNow() }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        editor.setMarkdown(start)
        service.letGo()
        await saving.value
        XCTAssertTrue(editor.owesDeletion)
        await editor.goOn(asDraft: try XCTUnwrap(editor.savedDraftID))
        XCTAssertFalse(editor.owesDeletion)
        await model.compose.closeWindow(editor)
        XCTAssertEqual(service.savedDraftCount, 1)
    }

    /// With the text deleted but a recipient added, the subject changed or
    /// a file of the user's attached, the draft stays.
    func testAnEmptiedReplyWithAnotherChangeStays() async throws {
        let changes: [(String, @MainActor (QuickReplyModel) -> Void)] = [
            ("recipient", { $0.compose.typeAddress("anna@example.org,", in: .to) }),
            ("subject", { $0.compose.setSubject("Another subject") }),
            ("attachment", { $0.compose.attach([IncomingFile(filename: "own.txt", mime: "text/plain", data: Data([2]))]) }),
        ]
        for (name, change) in changes {
            let (service, model, quick, draftID) = try await savedQuickReply()
            quick.setUserText("")
            change(quick)
            XCTAssertFalse(quick.compose.isEmptiedAnswer, name)
            model.closeQuickReply()
            await quick.compose.windowDidClose()
            XCTAssertEqual(quick.compose.savedDraftID, draftID, name)
            XCTAssertNotNil(service.savedDraft(draftID), name)
            XCTAssertFalse(service.calls.contains("deleteDraft"), name)
        }
    }

    /// A saved reply with text stays, also after only its mode changed.
    func testAReplyWithTextStays() async throws {
        let (service, model, quick, draftID) = try await savedQuickReply()
        await model.setQuickReplyMode(.replyAll)
        model.closeQuickReply()
        await quick.compose.windowDidClose()
        XCTAssertNotNil(service.savedDraft(draftID))
    }

    /// A saved draft restored when its conversation opens and then emptied
    /// (or saved empty by an earlier version) is deleted on leaving.
    func testARestoredReplyEmptiedIsDeleted() async throws {
        for emptyWhenSaved in [false, true] {
            let (service, model, quick, draftID) = try await savedQuickReply()
            if emptyWhenSaved {
                quick.setUserText("")
                await quick.compose.saveNow()
            }
            model.reader.quickReply = nil
            await model.refreshDrafts()
            await model.open(1)
            await model.loadSavedQuickReply(in: model.reader)
            let restored: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            XCTAssertEqual(restored.compose.savedDraftID, draftID)
            XCTAssertEqual(restored.compose.isEmptiedAnswer, emptyWhenSaved)
            restored.setUserText("")
            model.reader.dropQuickReply()
            try await QuickReplyFixtures.waitUntil { restored.compose.savedDraftID == nil }
            XCTAssertNil(service.savedDraft(draftID), "saved empty: \(emptyWhenSaved)")
        }
    }

    /// A restored reply left as it was saved (with text) stays.
    func testARestoredReplyWithTextStays() async throws {
        let (service, model, _, draftID) = try await savedQuickReply()
        model.reader.quickReply = nil
        await model.refreshDrafts()
        await model.open(1)
        await model.loadSavedQuickReply(in: model.reader)
        let restored: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        model.reader.dropQuickReply()
        await restored.compose.windowDidClose()
        XCTAssertNotNil(service.savedDraft(draftID))
        XCTAssertFalse(service.calls.contains("deleteDraft"))
    }

    /// The compose window: a reply typed, saved and emptied is deleted when
    /// the window closes; a new message is not a reply and stays.
    func testComposeWindowDeletesAnEmptiedReplyOnly() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.reply(to: 1, all: false)
        let reply: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        let start: String = reply.draft.markdown
        reply.setMarkdown("Hello" + start)
        await reply.saveNow()
        let replyID: Int64 = try XCTUnwrap(reply.savedDraftID)
        reply.setMarkdown(start)
        await reply.windowDidClose()
        XCTAssertNil(service.savedDraft(replyID))
        XCTAssertNil(reply.savedDraftID)

        let fresh: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: 1), accounts: [], initialFocus: .to, service: service)
        fresh.setMarkdown("Hello")
        await fresh.saveNow()
        let freshID: Int64 = try XCTUnwrap(fresh.savedDraftID)
        fresh.setMarkdown("")
        XCTAssertFalse(fresh.isEmptiedAnswer)
        await fresh.windowDidClose()
        XCTAssertNotNil(service.savedDraft(freshID), "a new message is kept")
    }
}
