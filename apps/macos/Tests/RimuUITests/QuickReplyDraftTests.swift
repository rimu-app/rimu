import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Saved quick-reply drafts: a forward linked to its message
/// (`setDraftForwardOf`), reopening in the saved mode, reply versus reply
/// all, and the attachments inside the box.
@MainActor
final class QuickReplyDraftTests: XCTestCase {
    /// A forward from the quick reply is linked after its first save and
    /// comes back on its conversation as a forward with everything restored.
    func testQuickReplyForwardIsLinkedAndReopens() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setAttachments([AttachmentFile(filename: "q1-roadmap.pdf", mime: "application/pdf", data: Data([1, 2]))], for: 1)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Here is the roadmap, see page 3.")
        quick.compose.typeAddress("anna@example.org,", in: .to)
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertEqual(service.forwardLink(of: draftID), 1, "linked to the forwarded message")
        await quick.compose.saveNow()
        XCTAssertEqual(service.calls.filter { $0 == "setDraftForwardOf" }.count, 1, "linked once; the core keeps it")

        model.closeQuickReply()
        await model.refreshDrafts()
        model.reader.dropQuickReply()
        await model.open(1)
        XCTAssertEqual(model.savedQuickReplyEntry(threadID: 100)?.id, draftID, "found through forwardThreadId")
        await model.loadSavedQuickReply(in: model.reader)
        let idle: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertFalse(idle.isOpen)
        XCTAssertEqual(idle.mode, .forward, "the idle field shows the forward icon")
        XCTAssertEqual(idle.firstLine, "Here is the roadmap, see page 3.")
        XCTAssertTrue(idle.hasDraft)

        await model.perform(.reply)
        let reopened: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertTrue(reopened.isOpen)
        XCTAssertEqual(reopened.mode, .forward, "r reopens it in its own mode")
        XCTAssertEqual(reopened.userText, "Here is the roadmap, see page 3.")
        XCTAssertTrue(reopened.hasTail)
        XCTAssertEqual(reopened.compose.chips(in: .to).map(\.label), ["anna@example.org"])
        XCTAssertEqual(reopened.compose.draft.attachments.map(\.filename), ["q1-roadmap.pdf"])
        XCTAssertEqual(reopened.compose.savedDraftID, draftID)
    }

    /// A forward started in a compose window is not linked.
    func testComposeWindowForwardIsNotLinked() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.forward(1)
        let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        compose.setSubject("Fwd: plans")
        await compose.saveNow()
        XCTAssertNotNil(compose.savedDraftID)
        XCTAssertFalse(service.calls.contains("setDraftForwardOf"))
    }

    /// Switching a saved forward to a reply clears its link.
    func testForwardTurnedReplyIsUnlinked() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("x")
        await quick.compose.saveNow()
        let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        await model.setQuickReplyMode(.reply)
        await quick.compose.saveNow()
        XCTAssertNil(service.forwardLink(of: draftID))
    }

    /// A saved reply all comes back as a reply all, a reply as a reply.
    func testSavedReplyAllReopensAsReplyAll() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.replyAll)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("All of you")
        model.closeQuickReply()
        await quick.compose.saveNow()
        await model.refreshDrafts()
        model.reader.dropQuickReply()
        await model.open(1)

        await model.perform(.reply)
        let restored: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(restored.mode, .replyAll)
        XCTAssertEqual(restored.userText, "All of you")
        XCTAssertEqual(restored.compose.chips(in: .cc).map(\.label), ["carl@example.com"])
    }

    /// The pure rule: reply all when everyone reply all adds is in the draft.
    func testSavedReplyModeRule() {
        let reply: [String] = ["Mira <mira@x.org>"]
        let all: [String] = ["mira@x.org", "carl@x.org", "dana@x.org"]
        XCTAssertEqual(QuickReplyText.savedReplyMode(draft: ["mira@x.org"], reply: reply, replyAll: all), .reply)
        XCTAssertEqual(
            QuickReplyText.savedReplyMode(draft: ["mira@x.org", "Carl <CARL@x.org>", "dana@x.org", "eve@x.org"], reply: reply, replyAll: all),
            .replyAll)
        XCTAssertEqual(QuickReplyText.savedReplyMode(draft: ["mira@x.org", "carl@x.org"], reply: reply, replyAll: all), .reply)
        XCTAssertEqual(QuickReplyText.savedReplyMode(draft: ["mira@x.org"], reply: reply, replyAll: reply), .reply)
        XCTAssertEqual(
            QuickReplyText.savedReplyMode(draft: ["Rémi@x.org"], reply: ["Rémi@x.org"], replyAll: ["Rémi@x.org", "rémi@x.org"]), .reply)
    }

    /// Removing an attachment in the box's row keeps the box's text in step.
    func testAttachmentRemovalInTheBox() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setAttachments([AttachmentFile(filename: "milestones.xlsx", mime: "application/vnd.ms-excel", data: Data([1]))], for: 1)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        let attachment: ComposeAttachment = try XCTUnwrap(quick.compose.draft.attachments.first)
        quick.removeAttachment(attachment.id)
        XCTAssertTrue(quick.compose.draft.attachments.isEmpty)
    }
}
