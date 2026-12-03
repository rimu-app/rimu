import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// When a quick reply counts as untouched (nothing is saved): opened and
/// closed without typing, also after only its mode or its message changed.
@MainActor
final class QuickReplyUntouchedTests: XCTestCase {
    /// Close the box as the app does (Esc, then leaving the conversation)
    /// and wait for any save it started.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - quick: The quick reply.
    private func closeAndLeave(_ model: AppModel, _ quick: QuickReplyModel) async {
        model.closeQuickReply()
        model.reader.dropQuickReply()
        await quick.compose.windowDidClose()
        await quick.compose.saveChain?.value
    }

    /// A box opened in any mode and closed with nothing typed saves no draft.
    func testOpenedAndClosedSavesNothing() async throws {
        for mode in QuickReplyMode.allCases {
            let service: FakeMailService = QuickReplyFixtures.makeService()
            service.setAttachments([AttachmentFile(filename: "a.pdf", mime: "application/pdf", data: Data([1]))], for: 1)
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.openQuickReply(mode)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("")
            quick.syncTail()
            XCTAssertTrue(quick.compose.isUntouched, "\(mode)")
            XCTAssertFalse(quick.hasDraft, "\(mode)")
            await closeAndLeave(model, quick)
            XCTAssertFalse(service.calls.contains("saveDraft"), "\(mode)")
        }
    }

    /// Changing only the mode (the menu, `a`, `f`) or the message answered
    /// leaves the box untouched: it holds what a new box would start with.
    func testChangingOnlyTheModeOrTheMessageSavesNothing() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setAttachments([AttachmentFile(filename: "a.pdf", mime: "application/pdf", data: Data([1]))], for: 1)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)

        await model.setQuickReplyMode(.replyAll)
        XCTAssertTrue(quick.compose.isUntouched, "reply all")
        await model.perform(.forward)
        XCTAssertEqual(quick.mode, .forward)
        XCTAssertTrue(quick.compose.isUntouched, "forward, with its original and attachments")
        await model.openQuickReply(.reply, to: 3)
        XCTAssertEqual(quick.targetID, 3)
        XCTAssertTrue(quick.compose.isUntouched, "another message")
        await model.replyToLatestInstead()
        XCTAssertTrue(quick.compose.isUntouched, "the latest again")
        XCTAssertFalse(quick.hasDraft)

        await closeAndLeave(model, quick)
        XCTAssertFalse(service.calls.contains("saveDraft"))
    }

    /// What the user did survives a change of mode as a change: typed text,
    /// an added recipient, an attached file each keep the draft worth saving.
    func testUserChangesStayChangesAcrossModes() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hi")
        await model.setQuickReplyMode(.replyAll)
        XCTAssertFalse(quick.compose.isUntouched, "typed text")

        quick.setUserText("")
        XCTAssertTrue(quick.compose.isUntouched, "the text deleted again")
        quick.compose.typeAddress("anna@example.org,", in: .to)
        XCTAssertFalse(quick.compose.isUntouched, "an added recipient")
        await model.setQuickReplyMode(.reply)
        XCTAssertTrue(quick.compose.isUntouched, "the mode's own recipients replaced it")

        quick.compose.attach([IncomingFile(filename: "own.txt", mime: "text/plain", data: Data([2]))])
        await model.setQuickReplyMode(.forward)
        XCTAssertFalse(quick.compose.isUntouched, "the user's own attachment")
        await closeAndLeave(model, quick)
        XCTAssertTrue(service.calls.contains("saveDraft"))
    }
}
