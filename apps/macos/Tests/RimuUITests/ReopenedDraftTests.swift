import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A saved reply or forward opened again from Drafts holds what the user
/// saved: closing its window keeps it, with or without an edit, and a
/// change of its sender between two spellings of an accented letter is a
/// change like any other. The Addresses list of Settings tells such
/// spellings apart too.
@MainActor
final class ReopenedDraftTests: XCTestCase {
    /// `rémi@…` with é as one character.
    private static let composed: String = "r\u{e9}mi@xn--bcher-kva.example"
    /// The same visible text with e and a combining accent: another address to the core.
    private static let decomposed: String = "re\u{301}mi@xn--bcher-kva.example"

    /// How a draft is started.
    private enum Kind: CaseIterable {
        /// A reply to message 1.
        case reply
        /// A forward of message 1.
        case forward
    }

    /// A model whose account sends from both spellings beside its own address.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async throws -> (FakeMailService, AppModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        for alias in [Self.composed, Self.decomposed] {
            XCTAssertTrue(try service.addSenderAddress(accountId: 1, email: alias, displayName: "R\u{e9}mi"))
        }
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        return (service, model)
    }

    /// A reply or forward with "Saved text", sent from the composed
    /// spelling, saved, and its window closed.
    ///
    /// - Parameters:
    ///   - kind: Reply or forward.
    ///   - model: The app.
    /// - Returns: The saved draft's id.
    private func savedAnswer(_ kind: Kind, in model: AppModel) async throws -> Int64 {
        switch kind {
        case .reply:
            await model.reply(to: 1, all: false)
        case .forward:
            await model.forward(1)
        }
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        window.setMarkdown("Saved text" + window.draft.markdown)
        window.chooseFrom(accountID: 1, email: Self.composed)
        await window.saveNow()
        let id: Int64 = try XCTUnwrap(window.savedDraftID)
        await window.windowDidClose()
        model.compose.remove(window.id)
        return id
    }

    /// Open a saved draft again.
    ///
    /// - Parameters:
    ///   - id: The saved draft.
    ///   - model: The app.
    /// - Returns: Its window's model.
    private func reopen(_ id: Int64, in model: AppModel) async throws -> ComposeModel {
        await model.openSavedDraft(id)
        return try XCTUnwrap(model.compose.models.values.first { $0.savedDraftID == id })
    }

    /// The bytes of an address, to compare senders exactly.
    ///
    /// - Parameter address: The address.
    /// - Returns: Its UTF-8 bytes.
    private func bytes(_ address: String?) -> [UInt8]? {
        address.map { Array($0.utf8) }
    }

    /// Opened again and closed without an edit, a saved reply or forward
    /// stays as it was saved.
    func testClosingAReopenedAnswerWithoutAnEditKeepsIt() async throws {
        for kind in Kind.allCases {
            let (service, model) = try await makeApp()
            let id: Int64 = try await savedAnswer(kind, in: model)
            let before: DraftInfo = try XCTUnwrap(service.savedDraft(id))

            let window: ComposeModel = try await reopen(id, in: model)
            XCTAssertTrue(window.isUntouched, "\(kind): as it was saved")
            XCTAssertFalse(window.isEmptiedAnswer, "\(kind): what was saved is the user's work")
            await window.windowDidClose()
            model.compose.remove(window.id)

            XCTAssertEqual(service.savedDraft(id), before, "\(kind)")
            XCTAssertFalse(service.calls.contains("deleteDraft"), "\(kind)")
            let again: ComposeModel = try await reopen(id, in: model)
            XCTAssertTrue(again.draft.markdown.hasPrefix("Saved text"), "\(kind)")
            XCTAssertEqual(bytes(again.draft.fromAddress), bytes(Self.composed), "\(kind)")
        }
    }

    /// Opened again with only From changed to the other spelling, the
    /// draft has changed: it is saved with the new sender's bytes and its
    /// text, and closing keeps it.
    func testChangingOnlyTheSpellingOfFromSavesAReopenedAnswer() async throws {
        for kind in Kind.allCases {
            let (service, model) = try await makeApp()
            let id: Int64 = try await savedAnswer(kind, in: model)

            let window: ComposeModel = try await reopen(id, in: model)
            window.chooseFrom(accountID: 1, email: Self.decomposed)
            XCTAssertEqual(bytes(window.draft.fromAddress), bytes(Self.decomposed), "\(kind)")
            XCTAssertFalse(window.isUntouched, "\(kind): the sender changed")
            XCTAssertFalse(window.isEmptiedAnswer, "\(kind)")
            XCTAssertNotNil(window.autosaveTask, "\(kind): the change schedules a save")
            await window.windowDidClose()
            model.compose.remove(window.id)

            let saved: DraftInfo = try XCTUnwrap(service.savedDraft(id), "\(kind): still there")
            XCTAssertEqual(bytes(saved.fromAddress), bytes(Self.decomposed), "\(kind)")
            XCTAssertTrue(saved.markdown.hasPrefix("Saved text"), "\(kind)")
            let again: ComposeModel = try await reopen(id, in: model)
            XCTAssertTrue(again.draft.markdown.hasPrefix("Saved text"), "\(kind)")
            XCTAssertEqual(bytes(again.draft.fromAddress), bytes(Self.decomposed), "\(kind)")
            XCTAssertEqual(bytes(again.currentFrom?.email), bytes(Self.decomposed), "\(kind): the From line")
        }
    }

    /// A saved draft opened again and closed without an edit is not
    /// written again; an edit that was saved and then taken back is,
    /// so the saved draft is the user's final text.
    func testAnEditTakenBackAfterASaveIsSavedAgain() async throws {
        let (service, model) = try await makeApp()
        let id: Int64 = try await savedAnswer(.reply, in: model)
        let saves: Int = service.calls.filter { $0 == "saveDraft" }.count

        let untouched: ComposeModel = try await reopen(id, in: model)
        await untouched.windowDidClose()
        model.compose.remove(untouched.id)
        XCTAssertEqual(service.calls.filter { $0 == "saveDraft" }.count, saves, "nothing to write")

        let window: ComposeModel = try await reopen(id, in: model)
        let start: String = window.draft.markdown
        window.setMarkdown("Edited. " + start)
        await window.saveNow()
        XCTAssertEqual(service.savedDraft(id)?.markdown, "Edited. " + start)
        window.setMarkdown(start)
        XCTAssertTrue(window.isUntouched, "as it was opened")
        await window.windowDidClose()
        XCTAssertEqual(service.savedDraft(id)?.markdown, start, "the final text is what is saved")

        // A change only in how an accented letter of the text is typed is a change too.
        window.setMarkdown("re\u{301}sume\u{301} " + start)
        await window.saveNow()
        window.setMarkdown("r\u{e9}sum\u{e9} " + start)
        XCTAssertNotNil(window.autosaveTask)
        await window.windowDidClose()
        XCTAssertEqual(
            service.savedDraft(id).map { Array($0.markdown.utf8) }, Array(("r\u{e9}sum\u{e9} " + start).utf8))
    }

    /// A reply written, saved and emptied in one window is still deleted
    /// when the window closes, also when its sender is one of the two spellings.
    func testAnAnswerEmptiedInItsOwnWindowIsStillDeleted() async throws {
        let (service, model) = try await makeApp()
        await model.reply(to: 1, all: false)
        let window: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        let start: ComposeDraft = window.draft
        window.setMarkdown("Hello" + start.markdown)
        window.chooseFrom(accountID: 1, email: Self.decomposed)
        await window.saveNow()
        let id: Int64 = try XCTUnwrap(window.savedDraftID)

        // The text gone but the sender still another: not emptied.
        window.setMarkdown(start.markdown)
        XCTAssertFalse(window.isEmptiedAnswer)
        // Back to how the window started: emptied, and deleted on close.
        window.draft = start
        XCTAssertTrue(window.isEmptiedAnswer)
        await window.windowDidClose()
        XCTAssertNil(service.savedDraft(id))
    }

    /// Two drafts whose senders differ only in the spelling of an
    /// accented letter are not equal; drafts with the same sender bytes are.
    func testDraftsAreToldApartByTheBytesOfTheirSender() {
        var one: ComposeDraft = ComposeDraft(accountID: 1)
        var other: ComposeDraft = one
        one.fromAddress = Self.composed
        other.fromAddress = Self.decomposed
        XCTAssertNotEqual(one, other)
        other.fromAddress = String(decoding: Array(Self.composed.utf8), as: UTF8.self)
        XCTAssertEqual(one, other)
        other.fromAddress = nil
        XCTAssertNotEqual(one, other)
        XCTAssertEqual(bytes(one.info().fromAddress), bytes(Self.composed), "the core gets the bytes chosen")
    }

    /// Settings › Accounts › Addresses: the two spellings are two rows,
    /// and Make default and Remove on a row reach that row's address.
    func testTheAddressesListTellsTheTwoSpellingsApart() async throws {
        let (_, model) = try await makeApp()
        /// The account as the sidebar has it now.
        func account() throws -> AccountInfo {
            try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        }
        /// The address that is the default now, as bytes.
        func defaultBytes() throws -> [UInt8]? {
            bytes(SenderAddresses.all(of: try account()).first(where: \.isDefault)?.email)
        }
        let rows: [SenderAddressInfo] = SenderAddresses.all(of: try account())
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(Set(rows.map(\.rowID)).count, 3, "every row has its own identity")
        XCTAssertNotEqual(SenderAddresses.identity(of: Self.composed), SenderAddresses.identity(of: Self.decomposed))

        for chosen in [Self.decomposed, Self.composed] {
            await model.makeDefaultSender(chosen, account: 1)
            XCTAssertEqual(try defaultBytes(), bytes(chosen))
        }
        // Remove the row that is not the default: the other row and the default stay.
        await model.removeSenderAddress(Self.decomposed, account: 1)
        let left: [[UInt8]] = SenderAddresses.all(of: try account()).map { Array($0.email.utf8) }
        XCTAssertEqual(left, [Array("me@example.com".utf8), Array(Self.composed.utf8)])
        XCTAssertEqual(try defaultBytes(), bytes(Self.composed))
        // Its undo brings that very address back.
        await model.perform(.undo)
        let back: [[UInt8]] = SenderAddresses.all(of: try account()).map { Array($0.email.utf8) }
        XCTAssertTrue(back.contains(Array(Self.decomposed.utf8)))
        XCTAssertEqual(back.count, 3)
    }
}
