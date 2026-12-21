import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A window does not write a draft the saved draft already holds. What
/// else a save does still happens then: a save error that no longer
/// applies goes away, and a forward's link to its message, when storing
/// it failed, is stored.
@MainActor
final class SkippedSaveRecoveryTests: XCTestCase {
    /// How often the fake was asked to write a draft.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The number of `saveDraft` calls.
    private func saves(_ service: FakeMailService) -> Int {
        service.calls.filter { $0 == "saveDraft" }.count
    }

    /// Text A is saved, the save of text B fails, and the text is
    /// changed back to A: the saved draft holds what is in the box, so
    /// the error is gone, Esc leaves the box closed, and nothing is
    /// written again.
    func testASaveErrorGoesAwayWhenTheTextIsTheSavedTextAgain() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Text A")
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        let written: DraftInfo = try XCTUnwrap(service.savedDraft(draftID))

        service.failSave(with: RimuError.Storage(message: "disk full"))
        quick.setUserText("Text B")
        await quick.compose.saveNow()
        XCTAssertNotNil(quick.compose.saveError, "the save of B failed")

        service.failSave(with: nil)
        quick.setUserText("Text A")
        let before: Int = saves(service)
        model.closeQuickReply()
        try await QuickReplyFixtures.waitUntil { quick.compose.saveError == nil }
        // Let the close finish: it opens the box again on an error.
        await quick.compose.windowDidClose()
        await Task.yield()

        XCTAssertNil(quick.compose.saveError, "the saved draft holds the text")
        XCTAssertFalse(quick.isOpen, "the box stays closed")
        XCTAssertEqual(saves(service), before, "the draft is not written again")
        XCTAssertEqual(service.savedDraft(draftID), written)
    }

    /// The control: while the text differs from the saved draft and the
    /// save keeps failing, the error stays and Esc opens the box again.
    func testASaveErrorStaysWhileTheTextIsNotSaved() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Text A")
        await quick.compose.saveNow()

        service.failSave(with: RimuError.Storage(message: "disk full"))
        quick.setUserText("Text B")
        model.closeQuickReply()
        try await QuickReplyFixtures.waitUntil { quick.isOpen }
        XCTAssertNotNil(quick.compose.saveError)
    }

    /// A quick forward's text is saved and the link to the forwarded
    /// message fails to store; the list of drafts has the draft without
    /// its link. Closing without another edit stores the link, does not
    /// write the draft again, and tells the app: the conversation finds
    /// its forward again, with nothing refreshed by hand.
    func testAForwardLinkThatFailedIsStoredOnAnUnchangedClose() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("See below.")
        quick.compose.typeAddress("anna@example.org,", in: .to)

        service.failForwardLink(with: RimuError.Storage(message: "busy"))
        let before: Int = saves(service)
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertNil(service.forwardLink(of: draftID), "the first link failed")
        XCTAssertNil(quick.compose.saveError, "the text is saved")
        // The app's list has the draft, not linked to the conversation.
        try await QuickReplyFixtures.waitUntil { model.drafts.contains { $0.id == draftID } }
        XCTAssertNil(model.savedQuickReplyEntry(threadID: 100))

        service.failForwardLink(with: nil)
        model.closeQuickReply()
        try await QuickReplyFixtures.waitUntil { service.forwardLink(of: draftID) == 1 }
        try await QuickReplyFixtures.waitUntil { model.savedQuickReplyEntry(threadID: 100)?.id == draftID }

        // The box is gone from memory and the conversation opened again.
        model.reader.dropQuickReply()
        await model.open(1)
        await model.loadSavedQuickReply(in: model.reader)
        await model.perform(.reply)
        let reopened: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(reopened.compose.savedDraftID, draftID, "the same draft")
        XCTAssertEqual(reopened.mode, .forward)
        XCTAssertEqual(reopened.compose.chips(in: .to).map(\.label), ["anna@example.org"])
        XCTAssertEqual(reopened.userText, "See below.")
        XCTAssertEqual(saves(service), before + 1, "the text was written once")
    }

    /// The link is cleared the same way: a quick forward turned into a
    /// reply while clearing its link fails is no longer found as the
    /// conversation's forward after an unchanged close.
    func testAForwardLinkThatFailedToClearIsClearedOnAnUnchangedClose() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("See below.")
        quick.compose.typeAddress("anna@example.org,", in: .to)
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        try await QuickReplyFixtures.waitUntil { model.savedQuickReplyEntry(threadID: 100)?.forwardOf == 1 }

        service.failForwardLink(with: RimuError.Storage(message: "busy"))
        await model.setQuickReplyMode(.reply)
        await quick.compose.saveNow()
        XCTAssertEqual(service.forwardLink(of: draftID), 1, "clearing the link failed")
        try await QuickReplyFixtures.waitUntil { model.drafts.first { $0.id == draftID }?.forwardOf == 1 }

        service.failForwardLink(with: nil)
        let before: Int = saves(service)
        model.closeQuickReply()
        try await QuickReplyFixtures.waitUntil { service.forwardLink(of: draftID) == nil }
        try await QuickReplyFixtures.waitUntil { model.drafts.first { $0.id == draftID }?.forwardOf == nil }
        XCTAssertEqual(saves(service), before, "the draft is not written again")
    }
}
