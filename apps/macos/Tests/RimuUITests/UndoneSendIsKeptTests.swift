import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Undo Send while its editor is there: the message is stored once at every
/// moment, in the Outbox or among the drafts, whatever fails or ends the app
/// in between, and what is written in the editor afterwards goes into that draft.
@MainActor
final class UndoneSendIsKeptTests: XCTestCase {
    /// Where the message is written.
    private enum Origin: String, CaseIterable {
        case window, quickReply
    }

    /// A message with a file that was sent and can be taken back.
    private struct Rig {
        let service: FakeMailService
        let model: AppModel
        let editor: ComposeModel
        let outboxID: Int64
    }

    /// Write a message with a file and send it.
    ///
    /// - Parameters:
    ///   - origin: Where.
    ///   - isSaved: Whether it was a saved draft before.
    /// - Returns: The rig.
    private func send(from origin: Origin, isSaved: Bool = false) async throws -> Rig {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let editor: ComposeModel
        switch origin {
        case .window:
            await model.start(.compose).value
            editor = try XCTUnwrap(model.compose.models.values.first)
            _ = model.compose.takePendingOpen()
        case .quickReply:
            await model.openQuickReply(.reply)
            editor = try XCTUnwrap(model.reader.quickReply?.compose)
        }
        editor.setAddresses(.to, "anna@example.com")
        editor.setSubject("First")
        editor.draft.attachments = [ComposeAttachment(filename: "a.pdf", mime: "application/pdf", data: Data([1]))]
        if isSaved {
            await editor.saveNow()
        }
        let sent: Int64? = await editor.send()
        await model.queuedRefreshTask?.value
        return Rig(service: service, model: model, editor: editor, outboxID: try XCTUnwrap(sent))
    }

    /// What the store has of the message, as after a crash at this moment.
    ///
    /// - Parameter rig: The rig.
    /// - Returns: The subjects in the Outbox and those of the drafts, each with its files.
    private func stored(_ rig: Rig) throws -> [String] {
        try rig.service.outbox(accountId: 1).map(\.subject)
            + rig.service.drafts().map { entry in
                let files: [String] = rig.service.savedDraft(entry.id)?.attachments.map(\.filename) ?? []
                return "\(entry.subject) \(files.joined(separator: ","))"
            }
    }

    /// Stopped at every call to the core: the message is stored once.
    func testTheMessageIsStoredOnceAtEveryMoment() async throws {
        let moments: [(String, FakeMailService.HoldPoint)] = [
            ("outgoingToDraft", .before), ("outgoingToDraft", .after), ("saveDraft", .before), ("saveDraft", .after),
        ]
        for origin in Origin.allCases {
            for isSaved in [false, true] {
                for (call, point) in moments {
                    let name: String = "\(origin.rawValue), saved before: \(isSaved), \(call) \(point)"
                    let rig: Rig = try await send(from: origin, isSaved: isSaved)
                    rig.service.hold(call, point)
                    let undoing: Task<Void, Never> = rig.model.startUndoFromBar()
                    try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
                    let isWaiting: Bool = call == "outgoingToDraft" && point == .before
                    XCTAssertEqual(try stored(rig), [isWaiting ? "First" : "First a.pdf"], name)
                    rig.service.letGo()
                    await undoing.value
                    XCTAssertEqual(try stored(rig), ["First a.pdf"], name)
                    XCTAssertEqual(rig.editor.phase, .editing, name)
                    XCTAssertNil(rig.model.notice, name)
                    let draftID: Int64 = try XCTUnwrap(rig.editor.savedDraftID, name)
                    XCTAssertEqual(rig.service.savedDraft(draftID)?.subject, "First", name)
                }
            }
        }
    }

    /// What is written while the text is saved again goes into the same draft.
    func testNewerTextGoesIntoTheSameDraft() async throws {
        for origin in Origin.allCases {
            let rig: Rig = try await send(from: origin)
            rig.service.hold("saveDraft", .before)
            let undoing: Task<Void, Never> = rig.model.startUndoFromBar()
            try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
            rig.editor.setSubject("Newer")
            rig.service.letGo()
            await undoing.value
            await rig.editor.saveNow()
            XCTAssertEqual(try stored(rig), ["Newer a.pdf"], origin.rawValue)
            XCTAssertFalse(rig.editor.hasUnsavedEdit, origin.rawValue)
        }
    }

    /// The disk is full when the editor's text is saved again: the draft the
    /// core made stays, the editor says why, and a later save goes into it.
    func testAFailedSaveLeavesTheDraft() async throws {
        for origin in Origin.allCases {
            let rig: Rig = try await send(from: origin)
            rig.service.failSave(with: RimuError.Storage(message: "disk is full"))
            await rig.model.startUndoFromBar().value
            XCTAssertEqual(try stored(rig), ["First a.pdf"], origin.rawValue)
            XCTAssertEqual(rig.editor.phase, .editing, origin.rawValue)
            XCTAssertNotNil(rig.editor.saveError, origin.rawValue)
            XCTAssertEqual(rig.model.drafts.map(\.subject), ["First"], "it is listed: \(origin.rawValue)")
            rig.service.failSave(with: nil)
            rig.editor.setSubject("Newer")
            await rig.editor.saveNow()
            XCTAssertEqual(try stored(rig), ["Newer a.pdf"], origin.rawValue)
        }
    }

    /// The store cannot take the message back: it waits in the Outbox as
    /// before, with its timer, and the notice says why.
    func testAFailedTakeBackLeavesTheMessage() async throws {
        let rig: Rig = try await send(from: .window)
        rig.service.takeBackError = RimuError.Storage(message: "database is locked")
        await rig.model.startUndoFromBar().value
        XCTAssertEqual(try stored(rig), ["First"])
        XCTAssertEqual(rig.editor.phase, .sent(outboxID: rig.outboxID))
        XCTAssertEqual(rig.model.notice?.hasPrefix("Undo failed: "), true)
        XCTAssertTrue(rig.model.delivery.pending.contains { if case .send(rig.outboxID, _) = $0 { true } else { false } })
    }

    /// The draft the core made is opened from the list before the editor
    /// hears of it: one editor has it, and it is stored once.
    func testADraftThatIsOpenedMeanwhileHasOneEditor() async throws {
        let rig: Rig = try await send(from: .window)
        rig.service.hold("outgoingToDraft", .after)
        let undoing: Task<Void, Never> = rig.model.startUndoFromBar()
        try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
        let draftID: Int64 = try XCTUnwrap(rig.service.drafts().first?.id)
        _ = await rig.model.openSavedDraft(draftID)
        XCTAssertEqual(rig.model.compose.editors(ofDraft: draftID).count, 1)
        rig.service.letGo()
        await undoing.value
        XCTAssertEqual(rig.model.compose.editors(ofDraft: draftID).count, 1)
        XCTAssertEqual(rig.model.compose.models.count, 1)
        XCTAssertEqual(try stored(rig), ["First a.pdf"])
        XCTAssertNil(rig.model.notice)
    }
}
