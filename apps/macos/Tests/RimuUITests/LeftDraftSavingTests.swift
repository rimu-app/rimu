import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// What the window of a draft without an account says about its saves: whether
/// the core has the text, not that no account does.
@MainActor
final class LeftDraftSavingTests: XCTestCase {
    /// The error of a store that cannot write.
    private let full: RimuError = RimuError.Storage(message: "disk full")

    /// Start the app on a store that has one draft without an account, "before".
    ///
    /// - Parameter service: The store.
    /// - Returns: The app and the draft's editor.
    private func open(in service: FakeMailService) async throws -> (model: AppModel, editor: ComposeModel) {
        service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal")
        _ = try service.keepLeftDraft(draftId: nil, draft: ComposeDraft(accountID: 0, markdown: "before").info())
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await model.loadInitialState()
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        return (model, editor)
    }

    /// The texts of the drafts the store has without an account.
    ///
    /// - Parameter service: The store.
    /// - Returns: The texts.
    private func texts(_ service: FakeMailService) throws -> [String] {
        try service.leftDrafts().map(\.draft.markdown)
    }

    /// A save the core took is a save: no error, and closing closes.
    func testAKeptEditIsSaved() async throws {
        let service: FakeMailService = FakeMailService()
        let (model, editor) = try await open(in: service)
        editor.setMarkdown("after")
        await editor.saveNow()
        XCTAssertNil(editor.saveError)
        XCTAssertNotNil(editor.savedText)
        XCTAssertEqual(try texts(service), ["after"])
        editor.setMarkdown("after that")
        await model.compose.closeWindow(editor)
        XCTAssertNil(editor.saveError)
        XCTAssertEqual(model.compose.takePendingOpen(), [])
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertEqual(try texts(service), ["after that"])
        XCTAssertEqual(try service.drafts().count, 0)
        // The next start opens it.
        let next: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await next.loadInitialState()
        XCTAssertEqual(next.compose.models.values.map(\.draft.markdown), ["after that"])
    }

    /// A draft that was only looked at closes too.
    func testAnUnchangedDraftCloses() async throws {
        let service: FakeMailService = FakeMailService()
        let (model, editor) = try await open(in: service)
        await model.compose.closeWindow(editor)
        XCTAssertNil(editor.saveError)
        XCTAssertEqual(model.compose.takePendingOpen(), [])
        XCTAssertEqual(try texts(service), ["before"])
    }

    /// A save the core refused says why, keeps the window and the app open,
    /// and is over once one works.
    func testAnEditThatCouldNotBeKeptSaysWhy() async throws {
        let service: FakeMailService = FakeMailService()
        let (model, editor) = try await open(in: service)
        service.failKeep(with: full)
        editor.setMarkdown("after")
        await editor.saveNow()
        XCTAssertEqual(editor.saveError, "Could not save the draft: disk full")
        XCTAssertNil(editor.savedText)
        await model.compose.closeWindow(editor)
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        let failed: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(failed, .failed([editor.id]))
        XCTAssertEqual(try texts(service), ["before"])
        service.failKeep(with: nil)
        let saved: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(saved, .saved)
        XCTAssertNil(editor.saveError)
        XCTAssertEqual(try texts(service), ["after"])
    }

    /// An account the user chose is where the draft belongs: that it could not
    /// be saved there shows, though the core has the text.
    func testAChosenAccountThatCannotSaveSaysWhy() async throws {
        let service: FakeMailService = FakeMailService()
        let (model, editor) = try await open(in: service)
        service.failSave(with: full)
        editor.chooseFrom(accountID: 2, email: "personal@example.com")
        editor.setMarkdown("after")
        await model.compose.closeWindow(editor)
        XCTAssertEqual(editor.saveError, "Could not save the draft: disk full")
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id])
        XCTAssertEqual(try texts(service), ["after"])
        service.failSave(with: nil)
        await model.compose.closeWindow(editor)
        XCTAssertNil(editor.saveError)
        XCTAssertEqual(try texts(service), [])
        XCTAssertEqual(try service.drafts().count, 1)
    }

    /// That a send needs an account is said when the user sends.
    func testSendingStillAsksForAnAccount() async throws {
        let service: FakeMailService = FakeMailService()
        let (_, editor) = try await open(in: service)
        editor.setAddresses(.to, "anna@example.com")
        await editor.saveNow()
        XCTAssertNil(editor.sendError)
        let sent: Int64? = await editor.send()
        XCTAssertNil(sent)
        XCTAssertEqual(editor.sendError, "Choose an account to send from.")
        XCTAssertNil(editor.saveError)
    }
}
