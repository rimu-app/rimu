import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Conversations (rows, thread actions, the thread view) and saved drafts with
/// attachments and inline images, over the fake service.
@MainActor
final class ThreadAndDraftTests: XCTestCase {
    /// The inbox.
    private let inbox: Int64 = 10

    /// One account; inbox 1...5 unread; messages 1, 2 and 3 form thread 100
    /// (3 oldest, 1 newest).
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages([1, 2, 3, 4, 5], to: inbox)
        service.setThread([1, 2, 3], threadId: 100)
        return service
    }

    /// A model with short delays; the inbox selected.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - autosaveDelay: The compose autosave delay.
    /// - Returns: The model.
    private func makeModel(_ service: FakeMailService, autosaveDelay: Duration = .seconds(3600)) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero,
            suggestionDebounce: .zero,
            autosaveDelay: autosaveDelay
        )
        await model.loadInitialState()
        await model.selectMailbox(inbox)
        return model
    }

    /// The only compose model.
    ///
    /// - Parameter model: The app model.
    /// - Returns: It.
    private func onlyDraft(_ model: AppModel) throws -> ComposeModel {
        XCTAssertEqual(model.compose.models.count, 1)
        return try XCTUnwrap(model.compose.models.values.first)
    }

    // MARK: Conversations

    /// Mailbox lists show one row per conversation with its count.
    func testConversationRowsAndCounts() async {
        let model: AppModel = await makeModel(makeService())
        XCTAssertEqual(model.list.rows.map(\.id), [1, 4, 5])
        XCTAssertEqual(model.list.rows.map(\.threadCount), [3, 1, 1])
        XCTAssertTrue(model.list.showsConversations)
    }

    /// Archive acts on the whole conversation with one thread call; one undo
    /// calls `undoAll` once and brings the row back.
    func testThreadArchiveAndSingleUndo() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)

        await model.perform(.archive)

        XCTAssertEqual(service.calls.filter { $0 == "archiveThread" }.count, 1)
        XCTAssertFalse(service.calls.contains("archive"))
        XCTAssertEqual(service.ids(in: inbox), [4, 5])
        XCTAssertEqual(model.list.rows.map(\.id), [4, 5])
        guard case .move(.group(let ids), _) = model.undo.offer?.kind else {
            return XCTFail("expected a grouped undo, got \(String(describing: model.undo.offer))")
        }
        XCTAssertEqual(ids.count, 3)

        await model.perform(.undo)

        XCTAssertEqual(service.undoAllCalls.count, 1)
        XCTAssertEqual(service.undoAllCalls.first?.count, 3)
        XCTAssertEqual(service.ids(in: inbox).sorted(), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.rows.map(\.id), [1, 4, 5])
    }

    /// When one message can no longer be put back, the list still shows the
    /// ones that were, with the notice.
    func testUndoOfPartOfAConversationShowsWhatCameBack() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.perform(.archive)
        XCTAssertFalse(model.list.rows.contains { $0.id == 1 })
        guard case .move(.group(let actions), _) = model.undo.offer?.kind else {
            return XCTFail("no undo of a conversation")
        }
        service.forgetUndo(of: actions[0])
        await model.perform(.undo)
        XCTAssertEqual(model.notice, AppModel.tooLateToUndo)
        XCTAssertTrue(model.list.rows.contains { [1, 2, 3].contains($0.id) }, "\(model.list.rows.map(\.id))")
    }

    /// Shift+U marks the whole conversation unread with one call and one undo.
    func testThreadMarkUnread() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(4)
        await model.perform(.next)
        await model.perform(.previous)
        await model.perform(.previous)  // back on the thread row
        XCTAssertEqual(model.list.selectedID, 1)
        await model.perform(.markRead)
        XCTAssertEqual([1, 2, 3].map { service.message($0)?.isRead }, [true, true, true])

        await model.perform(.markUnread)
        XCTAssertEqual(service.calls.filter { $0 == "setThreadRead" }.count, 2)
        XCTAssertEqual([1, 2, 3].map { service.message($0)?.isRead }, [false, false, false])
        XCTAssertEqual(model.list.selectedRow?.isRead, false)
        await model.perform(.undo)
        XCTAssertEqual(service.undoAllCalls.count, 1)
    }

    /// `s` stars the newest message of the conversation.
    func testStarTheNewestMessage() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.perform(.toggleStar)
        XCTAssertEqual(service.message(1)?.isStarred, true)
        XCTAssertEqual(service.message(3)?.isStarred, false)
    }

    /// Opening expands every unread message (here only the oldest) and marks
    /// it read; clicking and `n`/`p` expand others; a second click collapses.
    func testThreadViewExpansionAndMarkRead() async throws {
        let service: FakeMailService = makeService()
        _ = try service.setRead(mailboxId: inbox, messageId: 2, read: true)
        _ = try service.setRead(mailboxId: inbox, messageId: 1, read: true)
        let setUpCalls: Int = service.mainThreadCalls
        let model: AppModel = await makeModel(service)

        await model.open(1)

        XCTAssertEqual(model.reader.state.messages.map(\.id), [3, 2, 1], "oldest first")
        XCTAssertEqual(model.reader.state.messages.map(\.isExpanded), [true, false, false], "the unread one is expanded")
        XCTAssertEqual(model.reader.focusedID, 3)
        XCTAssertEqual([3, 2, 1].map { service.message($0)?.isRead }, [true, true, true], "the expanded one is now read")
        guard case .loaded = model.reader.state.messages[0].body else {
            return XCTFail("expected the expanded body to be rendered")
        }
        guard case .notLoaded = model.reader.state.messages[1].body else {
            return XCTFail("collapsed bodies render lazily")
        }

        await model.perform(.nextInThread)
        XCTAssertEqual(model.reader.focusedID, 2)
        XCTAssertEqual(service.message(2)?.isRead, true)
        XCTAssertEqual(model.reader.state.messages.map(\.isExpanded), [true, true, false])

        await model.expandMessage(1)
        XCTAssertEqual(service.message(1)?.isRead, true)
        XCTAssertEqual(model.list.selectedRow?.isRead, true, "the row is read once all messages are")
        XCTAssertEqual(model.reader.replyTargetID, 1, "replies go to the focused message (a click moved it)")

        await model.perform(.nextInThread)
        XCTAssertEqual(model.reader.focusedID, 1, "n stops at the newest")
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        XCTAssertEqual(model.reader.focusedID, 3, "p stops at the oldest")

        await model.toggleMessage(1)
        XCTAssertEqual(model.reader.state.messages.map(\.isExpanded), [true, true, false])
        XCTAssertEqual(model.reader.replyTargetID, 3, "after n/p, replies go to the focused message")
        XCTAssertEqual(service.mainThreadCalls, setUpCalls, "the model kept the bridge off the main thread")
    }

    /// With every message read, the newest is expanded; search rows open one message.
    func testThreadViewOpensNewestWhenAllRead() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.perform(.markRead)
        await model.open(4)
        await model.open(1)
        XCTAssertEqual(model.reader.state.messages.map(\.isExpanded), [false, false, true])

        service.setSearchHits("x", [2])
        model.updateSearch("x")
        await model.searchTask?.value
        await model.open(2)
        XCTAssertEqual(model.reader.state.messages.map(\.id), [3, 2, 1], "a search hit opens its whole conversation")
        XCTAssertEqual(
            model.reader.state.messages.filter(\.isExpanded).map(\.id), [2], "with the found message expanded")
    }

    // MARK: Drafts

    /// Edits save once, a second after the last one; the bar says "Saved …".
    func testAutosaveDebounce() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service, autosaveDelay: .milliseconds(50))
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        XCTAssertNil(draft.savedText)

        draft.setSubject("H")
        draft.setSubject("He")
        draft.setSubject("Hello")
        await draft.autosaveTask?.value

        XCTAssertEqual(service.calls.filter { $0 == "saveDraft" }.count, 1)
        let id: Int64 = try XCTUnwrap(draft.savedDraftID)
        XCTAssertEqual(service.savedDraft(id)?.subject, "Hello")
        XCTAssertTrue(draft.savedText?.hasPrefix("Saved ") ?? false)
        await model.refreshDrafts()
        XCTAssertEqual(model.drafts.map(\.id), [id])
    }

    /// An untouched new draft is never saved, even on close; a changed one is saved on close.
    func testSaveOnCloseAndNeverForUntouched() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let untouched: ComposeModel = try onlyDraft(model)
        await untouched.windowDidClose()
        model.compose.windowClosed(untouched.id)
        XCTAssertFalse(service.calls.contains("saveDraft"))

        await model.perform(.compose)
        let changed: ComposeModel = try onlyDraft(model)
        changed.setMarkdown("Hi" + changed.draft.markdown)
        await changed.windowDidClose()
        XCTAssertEqual(service.calls.filter { $0 == "saveDraft" }.count, 1)
        XCTAssertNotNil(changed.savedDraftID)
    }

    /// The Drafts row lists saved drafts; opening one reopens it, once.
    func testDraftsListAndReopen() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let first: ComposeModel = try onlyDraft(model)
        first.setSubject("Plan")
        first.setAddresses(.to, "anna@example.com")
        await first.windowDidClose()
        model.compose.windowClosed(first.id)
        let id: Int64 = try XCTUnwrap(first.savedDraftID)
        await model.refreshDrafts()
        XCTAssertEqual(model.drafts.first?.subject, "Plan")

        await model.select(.smart(.drafts))
        await model.openSavedDraft(id)
        let reopened: ComposeModel = try onlyDraft(model)
        XCTAssertEqual(reopened.savedDraftID, id)
        XCTAssertEqual(reopened.draft.subject, "Plan")
        XCTAssertEqual(reopened.draft.to, "anna@example.com")
        _ = model.compose.takePendingOpen()

        await model.openSavedDraft(id)
        XCTAssertEqual(model.compose.models.count, 1, "an open draft is brought forward, not opened twice")
        XCTAssertEqual(model.compose.takePendingOpen(), [reopened.id])
    }

    /// Send passes the saved draft id; undo send saves the draft again and reopens it.
    func testSendPassesSavedIDAndUndoResaves() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        draft.setAddresses(.to, "anna@example.com")
        await draft.saveNow()
        let savedID: Int64 = try XCTUnwrap(draft.savedDraftID)

        await draft.send()

        XCTAssertEqual(service.sentSavedDraftIDs, [savedID])
        XCTAssertEqual(service.savedDraftCount, 0, "the core deleted the saved draft")
        XCTAssertNil(draft.savedDraftID)

        await model.perform(.undo)

        XCTAssertEqual(service.savedDraftCount, 1, "undo saves the draft again")
        XCTAssertNotNil(draft.savedDraftID)
        XCTAssertEqual(draft.phase, .editing)
    }

    /// Discard deletes the saved draft.
    func testDiscardDeletes() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.perform(.compose)
        let draft: ComposeModel = try onlyDraft(model)
        draft.setSubject("x")
        await draft.saveNow()
        await draft.discard()
        XCTAssertEqual(service.calls.filter { $0 == "deleteDraft" }.count, 1)
        XCTAssertEqual(service.savedDraftCount, 0)
    }

    // MARK: Attachments

    /// A compose model over the fake.
    ///
    /// - Returns: The model.
    private func makeCompose() -> ComposeModel {
        let service: FakeMailService = makeService()
        return ComposeModel(
            draft: ComposeDraft(accountID: 1, to: "anna@example.com"),
            accounts: (try? service.accounts()) ?? [],
            initialFocus: .to,
            service: service,
            previewDebounce: .zero,
            autosaveDelay: .seconds(3600)
        )
    }

    /// Files attach and remove; the size guard warns above 20 MB and refuses above 25 MB.
    func testAttachingRemovingAndSizeGuard() {
        let compose: ComposeModel = makeCompose()
        XCTAssertTrue(compose.attach([IncomingFile(filename: "a.pdf", mime: "application/pdf", data: Data(count: 1000))]))
        XCTAssertEqual(compose.draft.attachments.map(\.filename), ["a.pdf"])
        XCTAssertNil(compose.attachmentNotice)
        XCTAssertEqual(compose.draft.info().attachments.first?.inlineCid, nil)

        let big: Data = Data(count: 21 * 1024 * 1024)
        XCTAssertTrue(compose.attach([IncomingFile(filename: "big.mov", mime: "video/quicktime", data: big)]))
        XCTAssertTrue(compose.attachmentNotice?.hasPrefix("Large message") ?? false)

        XCTAssertFalse(compose.attach([IncomingFile(filename: "more.mov", mime: "video/quicktime", data: Data(count: 5 * 1024 * 1024))]))
        XCTAssertTrue(compose.attachmentNotice?.hasPrefix("Too large") ?? false)
        XCTAssertEqual(compose.draft.attachments.count, 2)

        let bigID: UUID = compose.draft.attachments[1].id
        compose.removeAttachment(bigID)
        XCTAssertEqual(compose.draft.attachments.map(\.filename), ["a.pdf"])
        XCTAssertNil(compose.attachmentNotice)
    }

    /// An inline image inserts a cid reference; removing the image removes the
    /// reference; deleting the reference keeps the file as a plain attachment.
    func testInlineImages() throws {
        let compose: ComposeModel = makeCompose()
        let png: IncomingFile = IncomingFile(filename: "Hours [w47].png", mime: "image/png", data: Data([0x89, 0x50]))
        let reference: String = try XCTUnwrap(compose.addInlineImage(png))
        let cid: String = try XCTUnwrap(compose.draft.attachments.first?.inlineCid)
        XCTAssertEqual(reference, "![Hours w47](cid:\(cid)){width=fit}", "a new image starts at Best fit")

        compose.setMarkdown("Look:\n\(reference)\nThanks")
        XCTAssertEqual(InlineImages.references(in: compose.draft.markdown), [cid])
        XCTAssertEqual(compose.draft.info().attachments.first?.inlineCid, cid)
        XCTAssertTrue(compose.draft.attachments[0].isShownInline(in: compose.draft.markdown))

        compose.setMarkdown("Look:\nThanks")
        XCTAssertEqual(compose.draft.attachments.count, 1, "deleting the reference keeps the file")
        XCTAssertNil(compose.draft.info().attachments.first?.inlineCid, "it travels as a plain attachment")

        compose.setMarkdown("Look:\n\(reference)\nThanks")
        compose.removeAttachment(compose.draft.attachments[0].id)
        XCTAssertEqual(compose.draft.markdown, "Look:\n\nThanks", "removing the image removes its reference")

        compose.insertInlineImage(png)
        XCTAssertTrue(compose.pendingInsertion?.hasPrefix("![Hours w47](cid:") ?? false)
        compose.insertionHandled()
        XCTAssertNil(compose.pendingInsertion)
    }

    /// The preview serves only this draft's inline images, and rewrites `cid:` sources.
    func testComposeCIDHandlerServesOnlyItsDraft() throws {
        let first: ComposeModel = makeCompose()
        let second: ComposeModel = makeCompose()
        _ = first.addInlineImage(IncomingFile(filename: "a.png", mime: "image/png", data: Data([1])))
        _ = second.addInlineImage(IncomingFile(filename: "b.png", mime: "image/png", data: Data([2])))
        first.attach([IncomingFile(filename: "doc.pdf", mime: "application/pdf", data: Data([3]))])
        let firstCID: String = try XCTUnwrap(first.draft.attachments[0].inlineCid)
        let secondCID: String = try XCTUnwrap(second.draft.attachments[0].inlineCid)

        XCTAssertEqual(first.inlineImage(cid: firstCID)?.data, Data([1]))
        XCTAssertNil(first.inlineImage(cid: secondCID), "another draft's image is not served")
        XCTAssertNil(first.inlineImage(cid: "doc"), "plain attachments are not served")

        XCTAssertEqual(
            InlineImages.previewDocument(#"<img src="cid:x@rimu" alt="a">"#),
            #"<img src="rimu-cid:x@rimu" alt="a">"#
        )
    }
}
