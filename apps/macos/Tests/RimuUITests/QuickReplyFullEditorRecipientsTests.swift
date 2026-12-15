import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// "Full editor" (`⌘O`) after the recipients were changed in the quick
/// reply: the compose window gets To, Cc and Bcc as the box left them, and
/// the core is not asked for the reply's recipients again.
@MainActor
final class QuickReplyFullEditorRecipientsTests: XCTestCase {
    /// An open reply all (To: sender1@example.com, Cc: carl@example.com) over the shared fixtures.
    ///
    /// - Returns: The model, the fake service and the quick reply.
    private func openReplyAll() async throws -> (AppModel, FakeMailService, QuickReplyModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.replyAll)
        return (model, service, try XCTUnwrap(model.reader.quickReply))
    }

    /// The labels of a field's chips.
    ///
    /// - Parameters:
    ///   - field: The field.
    ///   - compose: The draft.
    /// - Returns: The labels, in order.
    private func labels(_ field: AddressField, of compose: ComposeModel) -> [String] {
        compose.chips(in: field).map(\.label)
    }

    /// Recipients removed and added in the box are the compose window's.
    func testFullEditorKeepsRecipientsChangedInTheBox() async throws {
        let (model, service, quick) = try await openReplyAll()
        let compose: ComposeModel = quick.compose
        XCTAssertEqual(labels(.to, of: compose), ["sender1@example.com"])
        XCTAssertEqual(labels(.cc, of: compose), ["carl@example.com"])

        compose.removeChip(at: 0, in: .to)
        compose.typeAddress("anna@example.org,", in: .to)
        compose.removeChip(at: 0, in: .cc)
        compose.typeAddress("dora@example.com,", in: .cc)
        compose.typeAddress("erin@example.com,", in: .bcc)
        let asked: Int = service.calls.filter { $0 == "replyDraft" }.count

        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))

        let opened: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertTrue(opened === compose)
        XCTAssertEqual(labels(.to, of: opened), ["anna@example.org"])
        XCTAssertEqual(labels(.cc, of: opened), ["dora@example.com"])
        XCTAssertEqual(labels(.bcc, of: opened), ["erin@example.com"])
        XCTAssertTrue(opened.showsCc && opened.showsBcc, "the window shows the rows that have recipients")
        let info: DraftInfo = opened.info()
        XCTAssertEqual([info.to, info.cc, info.bcc], [["anna@example.org"], ["dora@example.com"], ["erin@example.com"]])
        XCTAssertEqual(service.calls.filter { $0 == "replyDraft" }.count, asked, "recipients are not worked out again")
    }

    /// Fields emptied in the box stay empty in the compose window.
    func testFullEditorKeepsEmptiedFieldsEmpty() async throws {
        let (model, _, quick) = try await openReplyAll()
        quick.compose.removeChip(at: 0, in: .to)
        quick.compose.removeChip(at: 0, in: .cc)

        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))

        let opened: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(labels(.to, of: opened), [])
        XCTAssertEqual(labels(.cc, of: opened), [])
        let info: DraftInfo = opened.info()
        XCTAssertEqual([info.to, info.cc, info.bcc], [[], [], []])
    }

    /// An address still being typed in the box's input goes along as typed.
    func testFullEditorKeepsAnAddressBeingTyped() async throws {
        let (model, _, quick) = try await openReplyAll()
        quick.openAddressInput(.to)
        quick.compose.typeAddress("anna@exa", in: .to)

        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))

        let opened: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(labels(.to, of: opened), ["sender1@example.com"])
        XCTAssertEqual(opened.typing(in: .to), "anna@exa")
    }

    /// The changed recipients are what the compose window saves.
    func testTheChangedRecipientsAreSavedFromTheWindow() async throws {
        let (model, service, quick) = try await openReplyAll()
        quick.setUserText("Hi")
        quick.compose.removeChip(at: 0, in: .cc)
        quick.compose.typeAddress("erin@example.com,", in: .bcc)
        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))

        await quick.compose.windowDidClose()

        let saved: DraftInfo = try service.loadDraft(draftId: try XCTUnwrap(quick.compose.savedDraftID))
        XCTAssertEqual([saved.to, saved.cc, saved.bcc], [["sender1@example.com"], [], ["erin@example.com"]])
    }
}
