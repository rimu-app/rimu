import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Drafts written for an account while it is being removed, which no dialog
/// could name: none is lost, whatever they were written in and whether they
/// were closed before the account was gone. The removal is held in the fake.
@MainActor
final class DraftsWrittenDuringRemovalTests: XCTestCase {
    /// Accounts 1 "Work" (inbox 10 with the open conversation 1 to 3, and
    /// perhaps the waiting message 30) and 2 "Personal", with the removal of the first
    /// confirmed and held.
    ///
    /// - Parameter waits: Whether that message is in the Outbox.
    /// - Returns: The fake, a model over it and the removal.
    private func startRemoval(waits: Bool = false) async throws -> (FakeMailService, AppModel, Task<RemovalOutcome, Never>) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work", signature: "-- Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal", signature: "-- Personal")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        if waits {
            service.addOutboxEntry(
                id: 30, accountID: 1, subject: "Waiting", to: [Person(name: "Ann", email: "ann@example.com")],
                notBefore: Int64(Date().timeIntervalSince1970) + 3600, attachments: ["notes.txt"])
        }
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.outbox.refresh()
        model.askToRemove(1)
        XCTAssertNil(model.settings.removalRequest?.draftsText)
        service.holdRemoval()
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval() }
        try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
        return (service, model, removal)
    }

    /// End the removal and check that the one draft written meanwhile is back
    /// in its window without an account; then choose the other one and close
    /// the window: the draft is saved there.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    ///   - removal: The held removal.
    ///   - text: What the draft holds.
    ///   - files: The names of its files.
    private func assertComesBack(
        _ service: FakeMailService, _ model: AppModel, _ removal: Task<RemovalOutcome, Never>, text: String,
        files: [String] = [], line: UInt = #line
    ) async throws {
        _ = model.compose.takePendingOpen()
        service.releaseRemoval()
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .removed, line: line)
        XCTAssertEqual(try service.drafts().count, 0, line: line)
        XCTAssertEqual(model.compose.models.count, 1, line: line)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first, line: line)
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id], "its window opens", line: line)
        XCTAssertTrue(editor.draft.markdown.contains(text), line: line)
        XCTAssertEqual(editor.draft.attachments.map(\.filename), files, line: line)
        XCTAssertNil(editor.currentFrom, "the From field asks for an account", line: line)
        XCTAssertTrue(editor.holdsUnsaved, "closing does not drop it", line: line)
        editor.chooseFrom(accountID: 2, email: "personal@example.com")
        await model.compose.closeWindow(editor)
        XCTAssertEqual(try service.drafts().map(\.accountId), [2], line: line)
        XCTAssertTrue(model.compose.models.isEmpty, line: line)
    }

    /// Write a message with a file in a compose window and close the window.
    ///
    /// - Parameter model: The app.
    /// - Returns: The saved draft.
    private func writeAndClose(_ model: AppModel) async throws -> Int64 {
        model.openCompose(ComposeDraft.new(from: try XCTUnwrap(model.sidebar.accounts.first)), focus: .to)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        editor.setSubject("Late")
        editor.setMarkdown("Words of mine")
        editor.attach([IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))])
        await model.compose.closeWindow(editor)
        XCTAssertTrue(model.compose.models.isEmpty)
        return try XCTUnwrap(editor.savedDraftID)
    }

    /// A message written and closed.
    func testAClosedWindow() async throws {
        let (service, model, removal) = try await startRemoval()
        _ = try await writeAndClose(model)
        try await assertComesBack(service, model, removal, text: "Words of mine", files: ["notes.txt"])
    }

    /// The same, opened again to read it and closed, or still open: there is one window, once.
    func testAWindowOpenedAgain() async throws {
        for closes in [true, false] {
            let (service, model, removal) = try await startRemoval()
            await model.openSavedDraft(try await writeAndClose(model))
            let second: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            if closes {
                await model.compose.closeWindow(second)
                try await assertComesBack(service, model, removal, text: "Words of mine", files: ["notes.txt"])
            } else {
                service.releaseRemoval()
                _ = await removal.value
                XCTAssertEqual(model.compose.models.values.map(\.id), [second.id])
                XCTAssertNil(second.currentFrom)
                XCTAssertTrue(second.holdsUnsaved)
            }
        }
    }

    /// A window that is still being written when the account goes.
    func testAWindowThatIsClosing() async throws {
        let (service, model, removal) = try await startRemoval()
        model.openCompose(ComposeDraft.new(from: try XCTUnwrap(model.sidebar.accounts.first)), focus: .to)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        editor.setMarkdown("Words of mine")
        await editor.saveNow()
        editor.setMarkdown("Words of mine, more")
        // Stored at once, but the editor hears of it only after the account is gone.
        service.saveReturnDelay = 0.3
        model.compose.beginClosingWindow(editor)
        try await QuickReplyFixtures.waitUntil {
            (try? service.drafts().first).flatMap { service.savedDraft($0.id) }?.markdown.contains("more") == true
        }
        service.saveReturnDelay = 0
        try await assertComesBack(service, model, removal, text: "Words of mine, more")
    }

    /// How a draft's account changes around the save that is held.
    private enum Change: CaseIterable {
        /// Its first save writes it to Work, and Club is chosen meanwhile.
        case firstSave
        /// It is saved in Club, a save writes it to Work, and Club is chosen again.
        case thereAndBack
        /// Club is saved first; the save that waits for that one writes to Work, chosen meanwhile.
        case waitingSave
    }

    /// A draft that has another account by the time a save to the removed one
    /// returns: it is in the account chosen last, whether it was closed since or not.
    func testASaveToAnAccountThatIsNoLongerChosen() async throws {
        for change in Change.allCases {
            for (point, closes) in [(FakeMailService.HoldPoint.before, false), (.before, true), (.after, false), (.after, true)] {
                let name: String = "\(change), \(point), \(closes ? "closed" : "open")"
                let service: FakeMailService = FakeMailService()
                for (id, label) in [(1, "Work"), (2, "Personal"), (3, "Club")] as [(Int64, String)] {
                    service.addAccount(id: id, email: "\(label.lowercased())@example.com", displayName: label)
                    service.addMailbox(id: id * 10, accountID: id, name: "INBOX", kind: .inbox)
                }
                service.addMessages([1, 2, 3], to: 10, read: true)
                service.setThread([1, 2, 3], threadId: 100)
                let model: AppModel = await QuickReplyFixtures.makeModel(service)
                await model.perform(.reply)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                let editor: ComposeModel = quick.compose
                quick.setUserText("Words of mine")
                let chooseWork: @MainActor () -> Void = { quick.chooseFrom(accountID: 1, email: "work@example.com") }
                let chooseClub: @MainActor () -> Void = { quick.chooseFrom(accountID: 3, email: "club@example.com") }
                var saves: [Task<Void, Never>] = []
                switch change {
                case .firstSave:
                    break
                case .thereAndBack:
                    chooseClub()
                    await editor.saveNow()
                    chooseWork()
                case .waitingSave:
                    chooseClub()
                }
                service.hold("saveDraft", point)
                saves.append(Task { await editor.saveNow() })
                try await QuickReplyFixtures.waitUntil { service.isHolding }
                if change != .waitingSave {
                    chooseClub()
                }
                model.askToRemove(1)
                XCTAssertNil(model.settings.removalRequest?.draftsText, name)
                service.holdRemoval()
                let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval() }
                try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
                if change == .waitingSave {
                    saves.append(Task { await editor.saveNow() })
                    await Task.yield()
                    chooseWork()
                    // The first one returns, and the one that waited is held in its place.
                    service.letGo()
                    service.hold("saveDraft", point)
                    try await QuickReplyFixtures.waitUntil { service.isHolding }
                    chooseClub()
                }
                if closes {
                    model.reader.dropQuickReply()
                }
                service.releaseRemoval()
                try await QuickReplyFixtures.waitUntil { service.removedAccounts == [1] }
                try await Task.sleep(for: .milliseconds(40))
                service.letGo()
                for save in saves {
                    await save.value
                }
                let outcome: RemovalOutcome = await removal.value
                XCTAssertEqual(outcome, .removed, name)
                await editor.closeFinished()
                await editor.saveNow()
                XCTAssertNil(editor.saveError, name)
                XCTAssertEqual(try service.drafts().map(\.accountId), [3], name)
                let saved: DraftInfo? = try service.drafts().first.flatMap { service.savedDraft($0.id) }
                XCTAssertTrue(saved?.markdown.contains("Words of mine") ?? false, name)
            }
        }
    }

    /// A quick reply whose box was closed, or left for another conversation.
    func testAQuickReply() async throws {
        for leaves in [false, true] {
            let (service, model, removal) = try await startRemoval()
            await model.perform(.reply)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            quick.setUserText("Words of mine")
            if leaves {
                model.reader.quickReply = nil
                quick.compose.beginClose()
            } else {
                model.closeQuickReply()
            }
            await quick.compose.closeFinished()
            await quick.compose.saveFinished()
            try await QuickReplyFixtures.waitUntil { (try? service.drafts().count) == 1 }
            try await assertComesBack(service, model, removal, text: "Words of mine")
            XCTAssertNil(model.reader.quickReply)
        }
    }

    /// A `mailto:` link, written to and closed.
    func testAMailtoLink() async throws {
        let (service, model, removal) = try await startRemoval()
        model.compose(mailto: MailtoLink(to: ["ann@example.com"], subject: "Hi"))
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(editor.draft.accountID, 1)
        editor.setMarkdown("Words of mine")
        await model.compose.closeWindow(editor)
        try await assertComesBack(service, model, removal, text: "Words of mine")
    }

    /// A message that waited in the Outbox and was taken back to Drafts, or
    /// opened from there and closed.
    func testAMessageTakenBack() async throws {
        for opens in [false, true] {
            let (service, model, removal) = try await startRemoval(waits: true)
            if opens {
                await model.editOutgoing(30)
                await model.compose.closeWindow(try XCTUnwrap(model.compose.models.values.first))
            } else {
                await model.cancelOutgoing(30)
            }
            XCTAssertEqual(try service.drafts().count, 1)
            try await assertComesBack(service, model, removal, text: "Body of Waiting", files: ["notes.txt"])
        }
    }

    /// What the user threw away or gave another account does not come back.
    func testADiscardedOrMovedDraft() async throws {
        for moves in [false, true] {
            let (service, model, removal) = try await startRemoval()
            await model.openSavedDraft(try await writeAndClose(model))
            let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            if moves {
                editor.chooseFrom(accountID: 2, email: "personal@example.com")
                await model.compose.closeWindow(editor)
            } else {
                await editor.discard()
            }
            _ = model.compose.takePendingOpen()
            service.releaseRemoval()
            _ = await removal.value
            XCTAssertEqual(try service.drafts().map(\.accountId), moves ? [2] : [])
            XCTAssertEqual(model.compose.takePendingOpen(), [])
        }
    }

    /// After a removal that failed the draft is one of the account as before, and nothing holds its editor.
    func testAFailedRemoval() async throws {
        let (service, model, removal) = try await startRemoval()
        service.failRemove(with: RimuError.Storage(message: "database is locked"))
        let id: Int64 = try await writeAndClose(model)
        service.releaseRemoval()
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(try service.drafts().map(\.id), [id])
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertTrue(model.settings.namedDrafts.written(for: 1).isEmpty)
    }
}
