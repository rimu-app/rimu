import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Removing an account while drafts of it are open: the dialog names them,
/// and they are deleted or go to the account it names, as the user answers;
/// nothing changes accounts without that answer.
@MainActor
final class RemovedAccountDraftsTests: XCTestCase {
    /// Accounts 1 "Work" (inbox 10, conversation of messages 1 to 3, open),
    /// 2 "Personal" and 3 "Club".
    ///
    /// - Parameter accounts: How many of them there are.
    /// - Returns: The fake and a model over it.
    private func makeRig(accounts: Int = 3) async -> (service: FakeMailService, model: AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work", signature: "-- Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        if accounts > 1 {
            service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal", signature: "-- Personal")
            service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        }
        if accounts > 2 {
            service.addAccount(id: 3, email: "club@example.com", displayName: "Club", signature: "-- Club")
            service.addMailbox(id: 30, accountID: 3, name: "INBOX", kind: .inbox)
        }
        return (service, await QuickReplyFixtures.makeModel(service))
    }

    /// Open a compose window with a text in it.
    ///
    /// - Parameters:
    ///   - model: The model.
    ///   - accountID: The account.
    ///   - subject: The subject.
    /// - Returns: The window's editor.
    private func write(_ model: AppModel, from accountID: Int64 = 1, subject: String) throws -> ComposeModel {
        let known: Set<UUID> = Set(model.compose.models.keys)
        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == accountID })
        model.openCompose(ComposeDraft.new(from: account), focus: .to)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.first { !known.contains($0.key) }?.value)
        editor.setSubject(subject)
        editor.setMarkdown("Words" + editor.draft.markdown)
        return editor
    }

    /// The accounts of every draft in the store.
    ///
    /// - Parameter service: The fake.
    /// - Returns: Their ids, one for each draft.
    private func savedAccounts(_ service: FakeMailService) throws -> [Int64] {
        try service.drafts().compactMap { service.savedDraft($0.id)?.accountId }
    }

    // MARK: The question

    /// One draft, several, and none; one without a subject has no quotation marks.
    func testTheQuestionNamesTheOpenDrafts() {
        var request: RemovalRequest = RemovalRequest(
            accountID: 1, drafts: [RemovalRequest.Draft(id: UUID(), subject: "Q1 roadmap review")],
            keeper: RemovalRequest.Keeper(accountID: 2, name: "Personal"))
        XCTAssertEqual(request.draftsText, "1 open draft: “Q1 roadmap review”.")
        XCTAssertEqual(request.keepTitle, "Keep Draft in Personal")
        request.drafts = [RemovalRequest.Draft(id: UUID(), subject: "A"), RemovalRequest.Draft(id: UUID(), subject: "")]
        XCTAssertEqual(request.draftsText, "2 open drafts: “A”, (no subject).")
        XCTAssertEqual(request.keepTitle, "Keep Drafts in Personal")
        request.keeper = nil
        XCTAssertNil(request.keepTitle, "no other account, no Keep button")
        request.keeper = RemovalRequest.Keeper(accountID: 2, name: "Personal")
        request.drafts = []
        XCTAssertNil(request.draftsText)
        XCTAssertNil(request.keepTitle)
    }

    /// Only the account's own drafts count, in the order they were opened,
    /// and an untouched window is not one.
    func testOnlyDraftsOfTheAccountAreNamed() async throws {
        let (_, model) = await makeRig()
        _ = try write(model, subject: "A")
        _ = try write(model, from: 2, subject: "Other")
        _ = try write(model, subject: "B")
        model.openCompose(ComposeDraft.new(from: model.sidebar.accounts[0]), focus: .to)
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.draftsText, "2 open drafts: “A”, “B”.")
    }

    /// The button names the default account for new mail, else the first other one.
    func testTheKeeperIsTheDefaultForNewMail() async throws {
        let (_, model) = await makeRig()
        _ = try write(model, subject: "A")
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.keepTitle, "Keep Draft in Personal")
        model.general.newMailAccountID = 3
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.keepTitle, "Keep Draft in Club")
        model.general.newMailAccountID = 1
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.keepTitle, "Keep Draft in Personal", "never the account that goes")
    }

    // MARK: The answers

    /// Remove deletes every open draft of the account, wherever it is open,
    /// and saves none of them to another account.
    func testRemoveDeletesTheOpenDrafts() async throws {
        let (service, model) = await makeRig()
        let first: ComposeModel = try write(model, subject: "A")
        await first.saveNow()
        let second: ComposeModel = try write(model, subject: "B")
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Words")
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.drafts.count, 3)
        let outcome: RemovalOutcome = await model.confirmRemoval()
        XCTAssertEqual(outcome, .removed)
        for editor in [first, second, quick.compose] {
            XCTAssertTrue(editor.isDiscarded)
            await editor.saveNow(force: true)
        }
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertNil(model.reader.quickReply)
        XCTAssertFalse(try savedAccounts(service).contains { $0 != 1 }, "nothing went to another account")
    }

    /// Keep moves the drafts with text, files and quoted original to the
    /// account named, shows its address, signs for it, and saves them there.
    func testKeepMovesTheOpenDrafts() async throws {
        let (service, model) = await makeRig()
        model.general.newMailAccountID = 3
        let first: ComposeModel = try write(model, subject: "A")
        first.attach([IncomingFile(filename: "plan.pdf", mime: "application/pdf", data: Data([1, 2, 3]))])
        first.draft.quoted = QuotedOriginal(html: "<p>Before</p>", text: "Before")
        await first.saveNow()
        let old: Int64 = try XCTUnwrap(first.savedDraftID)
        let second: ComposeModel = try write(model, subject: "B")
        let other: ComposeModel = try write(model, from: 2, subject: "Other")
        model.askToRemove(1)
        let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(outcome, .removed)
        for editor in [first, second] {
            XCTAssertFalse(editor.isDiscarded)
            XCTAssertEqual(editor.draft.accountID, 3)
            XCTAssertEqual(editor.currentFrom?.email, "club@example.com", "the sender shown is the new one")
            XCTAssertTrue(editor.draft.markdown.hasPrefix("Words"))
            XCTAssertTrue(editor.draft.markdown.contains("-- Club"))
            XCTAssertFalse(editor.draft.markdown.contains("-- Work"))
            XCTAssertEqual(editor.accounts.map(\.id), [2, 3])
            let id: Int64 = try XCTUnwrap(editor.savedDraftID)
            XCTAssertNotEqual(id, old)
            XCTAssertEqual(service.savedDraft(id)?.accountId, 3)
        }
        XCTAssertEqual(first.draft.attachments.map(\.filename), ["plan.pdf"])
        XCTAssertEqual(first.draft.quoted?.text, "Before")
        XCTAssertEqual(other.draft.accountID, 2, "another account's draft stays where it is")
    }

    /// A saved draft opened again and not changed is kept too: it is saved in the new account.
    func testKeepSavesADraftThatWasNotChanged() async throws {
        let (service, model) = await makeRig()
        let id: Int64 = try service.saveDraft(
            draftId: nil, draft: ComposeDraft(accountID: 1, to: "", subject: "Old", markdown: "Words").info())
        await model.openSavedDraft(id)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.draftsText, "1 open draft: “Old”.")
        await model.confirmRemoval(keepsDrafts: true)
        let saved: Int64 = try XCTUnwrap(editor.savedDraftID)
        XCTAssertNotEqual(saved, id)
        XCTAssertEqual(service.savedDraft(saved)?.accountId, 2)
    }

    /// A quick reply whose conversation goes is kept in a compose window.
    func testAKeptQuickReplyMovesToAWindow() async throws {
        let (service, model) = await makeRig()
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Words")
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.drafts.map(\.id), [quick.compose.id])
        await model.confirmRemoval(keepsDrafts: true)
        XCTAssertNil(model.reader.quickReply)
        XCTAssertTrue(model.compose.models[quick.compose.id] === quick.compose)
        XCTAssertEqual(quick.compose.draft.accountID, 2)
        XCTAssertNil(quick.compose.draft.inReplyTo, "the message it answered is gone")
        let saved: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertEqual(service.savedDraft(saved)?.accountId, 2)
    }

    /// A quick reply in the account's conversation that is written from
    /// another account is not the removed account's: it is saved for its own.
    func testAQuickReplyFromAnotherAccountIsSavedForIt() async throws {
        let (service, model) = await makeRig()
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Words")
        quick.compose.chooseFrom(accountID: 3, email: "club@example.com")
        model.askToRemove(1)
        XCTAssertNil(model.settings.removalRequest?.draftsText)
        await model.confirmRemoval()
        XCTAssertNil(model.reader.quickReply)
        let saved: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
        XCTAssertEqual(service.savedDraft(saved)?.accountId, 3)
    }

    /// Two accounts may send from one address: the draft is told by its account, not by the address.
    func testAnAddressOfTwoAccounts() async throws {
        let (service, model) = await makeRig()
        for id in [Int64(1), 2] {
            _ = try service.addSenderAddress(accountId: id, email: "both@example.com", displayName: "Both")
        }
        await model.sidebar.load()
        let mine: ComposeModel = try write(model, subject: "Mine")
        mine.chooseFrom(accountID: 1, email: "both@example.com")
        let other: ComposeModel = try write(model, from: 2, subject: "Other")
        other.chooseFrom(accountID: 2, email: "both@example.com")
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.draftsText, "1 open draft: “Mine”.")
        await model.confirmRemoval()
        XCTAssertTrue(mine.isDiscarded)
        XCTAssertFalse(other.isDiscarded)
        XCTAssertEqual(other.draft.accountID, 2)
        XCTAssertEqual(other.draft.fromAddress, "both@example.com")
    }

    /// With the last account there is nobody to keep a draft; Remove deletes it.
    func testTheLastAccountHasNoKeeper() async throws {
        let (_, model) = await makeRig(accounts: 1)
        let editor: ComposeModel = try write(model, subject: "A")
        model.askToRemove(1)
        XCTAssertEqual(model.settings.removalRequest?.draftsText, "1 open draft: “A”.")
        XCTAssertNil(model.settings.removalRequest?.keepTitle)
        let outcome: RemovalOutcome = await model.confirmRemoval()
        XCTAssertEqual(outcome, .removedLast)
        XCTAssertTrue(editor.isDiscarded)
    }

    // MARK: What the dialog did not name

    /// A draft opened after the dialog was shown: it asks again, naming both, and removes nothing.
    func testADraftOpenedAfterTheDialogIsAskedAbout() async throws {
        let (service, model) = await makeRig()
        model.askToRemove(1)
        let late: ComposeModel = try write(model, subject: "Late")
        for keeps in [false, true] {
            model.settings.askToRemove(RemovalRequest(accountID: 1))
            let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: keeps)
            XCTAssertEqual(outcome, .notRemoved)
            XCTAssertEqual(service.removedAccounts, [])
            XCTAssertEqual(model.settings.removalRequest?.draftsText, "1 open draft: “Late”.")
            XCTAssertEqual(late.draft.accountID, 1)
        }
        let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(outcome, .removed, "the second answer covers it")
        XCTAssertEqual(late.draft.accountID, 2)
    }

    /// The account that would keep the drafts changed under the open dialog: it asks again.
    func testAnotherKeeperIsAskedAbout() async throws {
        let (service, model) = await makeRig()
        let editor: ComposeModel = try write(model, subject: "A")
        model.askToRemove(1)
        model.general.newMailAccountID = 3
        let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(outcome, .notRemoved)
        XCTAssertEqual(service.removedAccounts, [])
        XCTAssertEqual(editor.draft.accountID, 1)
        XCTAssertEqual(model.settings.removalRequest?.keepTitle, "Keep Draft in Club")
    }

    /// A draft opened while the account is being removed was in no question:
    /// it stays open with its text, in no other account, until the user
    /// chooses one in its From field.
    func testADraftOpenedDuringTheRemovalStaysWithoutAnAccount() async throws {
        let (service, model) = await makeRig(accounts: 2)
        let named: ComposeModel = try write(model, subject: "Named")
        model.askToRemove(1)
        service.holdRemoval()
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
        try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
        let late: ComposeModel = try write(model, subject: "Late")
        service.releaseRemoval()
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .removed)
        XCTAssertEqual(named.draft.accountID, 2)
        XCTAssertFalse(late.isDiscarded)
        XCTAssertTrue(late.draft.markdown.contains("Words"))
        XCTAssertEqual(late.draft.accountID, 1, "not moved")
        XCTAssertNil(late.currentFrom, "the From field asks for an account")
        XCTAssertEqual(try savedAccounts(service), [2], "only the named draft was saved")
        XCTAssertTrue(late.canChooseFrom, "even with one address left")
        late.openFromMenu()
        XCTAssertEqual(late.fromMenu?.items.map(\.email), ["personal@example.com"])
        late.chooseFrom(accountID: 2, email: "personal@example.com")
        await late.saveNow()
        let saved: Int64 = try XCTUnwrap(late.savedDraftID)
        XCTAssertEqual(service.savedDraft(saved)?.accountId, 2)
    }

    /// Another account is chosen in From while the drafts are being settled:
    /// during the look for the message the draft forwards, or while it is
    /// saved for the account the dialog named. The last choice counts, with
    /// its signature, in the window and in the one saved draft.
    func testAnAccountChosenWhileTheDraftsAreSettled() async throws {
        for whileSaving in [false, true] {
            let (service, model) = await makeRig()
            service.addMessages([21], to: 20, read: true)
            let editor: ComposeModel = try write(model, subject: "A")
            editor.forwardOf = 21
            await editor.saveNow()
            model.askToRemove(1)
            service.holdRemoval()
            let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
            try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
            if whileSaving {
                service.saveDelay = 0.3
                service.releaseRemoval()
                try await QuickReplyFixtures.waitUntil { editor.draft.accountID == 2 }
            } else {
                let entered: XCTestExpectation = expectation(description: "being settled")
                entered.assertForOverFulfill = false
                service.beforeMessageRowHook = {
                    entered.fulfill()
                    Thread.sleep(forTimeInterval: 0.3)
                }
                service.releaseRemoval()
                await fulfillment(of: [entered], timeout: 5)
                XCTAssertEqual(editor.draft.accountID, 1)
            }
            editor.chooseFrom(accountID: 3, email: "club@example.com")
            let outcome: RemovalOutcome = await removal.value
            XCTAssertEqual(outcome, .removed)
            service.saveDelay = 0
            await editor.saveNow()
            XCTAssertEqual(editor.draft.accountID, 3)
            XCTAssertEqual(editor.currentFrom?.email, "club@example.com")
            XCTAssertTrue(editor.draft.markdown.contains("-- Club"))
            XCTAssertFalse(editor.draft.markdown.contains("-- Personal"))
            XCTAssertEqual(try savedAccounts(service), [3], "saved once")
            let saved: Int64 = try XCTUnwrap(editor.savedDraftID)
            XCTAssertTrue(service.savedDraft(saved)?.markdown.contains("-- Club") == true)
            XCTAssertTrue(model.compose.models[editor.id] === editor, "its window stays")
        }
    }

    /// The same for a draft that Remove deletes: one that got another
    /// account in time is that account's.
    func testAnAccountChosenWhileTheDraftIsDeleted() async throws {
        let (service, model) = await makeRig()
        service.addMessages([21], to: 20, read: true)
        let editor: ComposeModel = try write(model, subject: "A")
        editor.forwardOf = 21
        await editor.saveNow()
        model.askToRemove(1)
        let entered: XCTestExpectation = expectation(description: "being settled")
        entered.assertForOverFulfill = false
        service.beforeMessageRowHook = {
            entered.fulfill()
            Thread.sleep(forTimeInterval: 0.3)
        }
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval() }
        await fulfillment(of: [entered], timeout: 5)
        editor.chooseFrom(accountID: 3, email: "club@example.com")
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .removed)
        XCTAssertFalse(editor.isDiscarded)
        XCTAssertEqual(try savedAccounts(service), [3])
    }

    /// A saved reply of another account, open and not changed: closing its
    /// window after the removal keeps it, as before.
    func testAnotherAccountsReplyIsKeptWhenItsWindowCloses() async throws {
        let (service, model) = await makeRig()
        service.addMessages([21], to: 20, read: true)
        var draft: ComposeDraft = ComposeDraft(accountID: 2, to: "ann@example.com", subject: "Re: A", markdown: "Words")
        draft.inReplyTo = 21
        let id: Int64 = try service.saveDraft(draftId: nil, draft: draft.info())
        await model.openSavedDraft(id)
        model.askToRemove(1)
        let outcome: RemovalOutcome = await model.confirmRemoval()
        XCTAssertEqual(outcome, .removed)
        await model.compose.closeWindow(try XCTUnwrap(model.compose.models.values.first))
        XCTAssertEqual(try service.drafts().map(\.id), [id])
    }

    /// A removal that failed changed no draft, and Retry asks about them again.
    func testRetryAsksAgain() async throws {
        let (service, model) = await makeRig()
        let editor: ComposeModel = try write(model, subject: "A")
        service.failRemove(with: RimuError.Storage(message: "database is locked"))
        model.askToRemove(1)
        let failed: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(editor.draft.accountID, 1)
        service.failRemove(with: nil)
        let retried: RemovalOutcome = await model.retryRemoval()
        XCTAssertEqual(retried, .notRemoved)
        XCTAssertEqual(service.removedAccounts, [])
        XCTAssertEqual(model.settings.removalRequest?.draftsText, "1 open draft: “A”.")
    }
}
