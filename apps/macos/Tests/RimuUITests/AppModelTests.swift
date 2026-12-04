import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Main window behaviour over the fake service: selection, keyboard steps,
/// read marking, archive and undo, search, and windowed loading.
@MainActor
final class AppModelTests: XCTestCase {
    /// The inbox used by the fixtures.
    private let inbox: Int64 = 10
    /// The archive used by the fixtures.
    private let archive: Int64 = 11

    /// Build a fake with one account, an inbox holding messages 1...count and an archive.
    ///
    /// - Parameter count: Number of inbox messages.
    /// - Returns: The fake.
    private func makeService(count: UInt64 = 5) -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: archive, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages(Array(1...count), to: inbox)
        return service
    }

    /// Build a model over a fake with instant undo expiry control and no debounce.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - pageSize: Rows per window.
    ///   - undo: The undo model.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(
        _ service: FakeMailService,
        pageSize: UInt32 = 100,
        undo: UndoModel = UndoModel(window: .seconds(60))
    ) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            pageSize: pageSize,
            searchDebounce: .zero,
            undo: undo
        )
        await model.loadInitialState()
        return model
    }

    /// Selecting a mailbox loads its rows; the default is All inboxes.
    func testMailboxSelectionLoadsRows() async {
        let service: FakeMailService = makeService()
        service.addMessages([42], to: archive, read: true)
        let model: AppModel = await makeModel(service)

        XCTAssertEqual(model.sidebar.selection, .smart(.allInboxes))
        XCTAssertEqual(model.list.source, .smart(.allInboxes))
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(Set(model.list.rows.compactMap(\.mailboxId)), [inbox], "smart rows name their mailbox")

        await model.selectMailbox(archive)
        XCTAssertEqual(model.sidebar.selectedMailboxID, archive)
        XCTAssertEqual(model.list.rows.map(\.id), [42])
        XCTAssertNil(model.list.selectedID)
        XCTAssertEqual(service.mainThreadCalls, 0, "bridge calls must stay off the main thread")
    }

    /// `j` and `k` move the selection one row and stop at both ends.
    func testNextAndPreviousStopAtTheEnds() async {
        let model: AppModel = await makeModel(makeService(count: 3))

        await model.perform(.previous)
        XCTAssertEqual(model.list.selectedID, 1, "k with no selection picks the first row")
        await model.perform(.previous)
        XCTAssertEqual(model.list.selectedID, 1, "k stops at the top")
        await model.perform(.next)
        await model.perform(.next)
        XCTAssertEqual(model.list.selectedID, 3)
        await model.perform(.next)
        XCTAssertEqual(model.list.selectedID, 3, "j stops at the bottom")
        await model.perform(.previous)
        XCTAssertEqual(model.list.selectedID, 2)
    }

    /// Opening a message renders it and marks it read, locally and in the core.
    func testOpeningMarksRead() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)

        await model.open(2)

        XCTAssertEqual(model.list.selectedRow?.isRead, true)
        XCTAssertEqual(service.message(2)?.isRead, true)
        XCTAssertEqual(model.sidebar.mailbox(id: inbox)?.unread, 4)
        guard case .thread(let row, let messages) = model.reader.state, case .loaded(let body) = messages.first?.body else {
            return XCTFail("expected a loaded reader, got \(model.reader.state)")
        }
        XCTAssertEqual(row.id, 2)
        XCTAssertEqual(body.document, "<p>Body 2</p>")
        XCTAssertNil(model.undo.offer, "opening is not an undoable action")
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// With unread mail above, archive opens the row above (mail is read
    /// from the bottom up); it stops at the top and then moves down.
    func testArchiveStepsUpWhileUnreadMailRemainsAbove() async {
        let model: AppModel = await makeModel(makeService())
        await model.open(3)

        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 2, "rows 1 and 2 are unread: up")

        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 1)

        await model.perform(.archive)
        XCTAssertEqual(model.list.rows.map(\.id), [4, 5])
        XCTAssertEqual(model.list.selectedID, 4, "nothing above: the next row")
    }

    /// Unread mail below does not change the direction: the next row opens.
    func testArchiveOpensTheNextRowWhenEverythingAboveIsRead() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: archive, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages([1, 2], to: inbox, read: true)
        service.addMessages([3, 4, 5], to: inbox)
        let model: AppModel = await makeModel(service)
        await model.open(3)

        await model.perform(.archive)

        XCTAssertEqual(model.list.selectedID, 4)
    }

    /// Archive removes the row, opens the next, offers undo; undo restores the row.
    func testArchiveRemovesRowAndUndoRestoresIt() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.open(2)

        await model.perform(.archive)

        XCTAssertEqual(model.list.rows.map(\.id), [1, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 3, "the next row opens")
        XCTAssertEqual(model.undo.offer?.messageID, 2)
        XCTAssertEqual(model.undo.offer?.label, "Archived")
        XCTAssertEqual(service.ids(in: inbox), [1, 3, 4, 5])

        await model.perform(.undo)

        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.list.selectedID, 2, "the restored message is selected again")
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 3, 4, 5])
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// Archiving the last row selects the one above it.
    func testArchivingTheLastRowSelectsThePreviousOne() async {
        let model: AppModel = await makeModel(makeService(count: 3))
        await model.open(3)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 2)
    }

    /// Star toggling updates the row and offers undo, which reverts it.
    func testStarToggleOffersUndo() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)

        await model.perform(.toggleStar)
        XCTAssertEqual(model.list.selectedRow?.isStarred, true)
        XCTAssertEqual(model.undo.offer?.label, "Starred")

        await model.perform(.undo)
        XCTAssertEqual(service.message(1)?.isStarred, false)
        XCTAssertEqual(model.list.selectedRow?.isStarred, false)
    }

    /// Shift+U marks unread and Shift+I marks read again.
    func testMarkUnreadAndRead() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)

        await model.perform(.markUnread)
        XCTAssertEqual(service.message(1)?.isRead, false)
        XCTAssertEqual(model.list.selectedRow?.isRead, false)
        XCTAssertEqual(model.undo.offer?.label, "Marked unread")

        await model.perform(.markRead)
        XCTAssertEqual(service.message(1)?.isRead, true)
    }

    /// The undo bar disappears when its window ends; the action stays in
    /// the history, so ⌘Z still takes it back.
    func testUndoOfferExpires() async {
        let gate: SleepGate = SleepGate()
        let undo: UndoModel = UndoModel(window: .seconds(5)) { _ in await gate.wait() }
        let model: AppModel = await makeModel(makeService(), undo: undo)
        await model.open(1)
        await model.perform(.archive)
        XCTAssertNotNil(model.undo.offer)

        await gate.open()
        await undo.expiryTask?.value

        XCTAssertNil(model.undo.offer)
        await model.perform(.undo)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5], "the history outlives the bar")
    }

    /// Typing a query replaces the list with hits; clearing returns to the mailbox.
    func testSearchReplacesTheListAndClearingRestoresIt() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [4, 2])
        let model: AppModel = await makeModel(service)
        await model.open(1)

        model.updateSearch("invoice")
        await model.searchTask?.value

        XCTAssertTrue(model.list.isSearch)
        XCTAssertEqual(model.list.rows.map(\.id), [4, 2])
        XCTAssertEqual(model.list.searchTotal, 2)
        XCTAssertEqual(model.list.rows.first?.snippet.contains { $0.highlighted && $0.text == "invoice" }, true)
        XCTAssertNil(model.sidebar.selection)
        XCTAssertEqual(model.reader.state, .empty)

        model.updateSearch("")
        await model.searchTask?.value

        XCTAssertFalse(model.list.isSearch)
        XCTAssertEqual(model.sidebar.selection, .smart(.allInboxes))
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5])
    }

    /// A query without hits shows an empty search.
    func testSearchWithoutHits() async {
        let model: AppModel = await makeModel(makeService())
        model.updateSearch("nothing")
        await model.searchTask?.value
        XCTAssertTrue(model.list.isSearch)
        XCTAssertTrue(model.list.rows.isEmpty)
        XCTAssertTrue(model.list.reachedEnd)
    }

    /// Arrow Down in the search field with results: the first result opens and
    /// the keyboard goes to the list (query and results stay), so `j` moves on.
    func testArrowDownMovesFromSearchToTheResults() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("invoice", [4, 2])
        let model: AppModel = await makeModel(service)
        model.updateSearch("invoice")
        await model.searchTask?.value

        await model.moveFromSearchToResults()

        XCTAssertEqual(model.list.selectedID, 4)
        XCTAssertEqual(model.reader.state.row?.id, 4)
        XCTAssertEqual(model.focusRequest, .list)
        XCTAssertEqual(model.searchText, "invoice")
        XCTAssertTrue(model.list.isSearch)
        XCTAssertEqual(model.list.rows.map(\.id), [4, 2])

        model.focusRequestHandled()
        await model.perform(.next)
        XCTAssertEqual(model.list.selectedID, 2)
    }

    /// Arrow Down does nothing without results, or with no search running.
    func testArrowDownWithoutResultsDoesNothing() async {
        let model: AppModel = await makeModel(makeService())
        await model.moveFromSearchToResults()
        XCTAssertNil(model.focusRequest, "no search: nothing to move to")
        XCTAssertNil(model.list.selectedID)

        model.updateSearch("nothing")
        await model.searchTask?.value
        await model.moveFromSearchToResults()
        XCTAssertNil(model.focusRequest)
        XCTAssertNil(model.list.selectedID)
        XCTAssertEqual(model.searchText, "nothing")
    }

    /// The key monitor takes Arrow Down only from a text field being edited, without modifiers.
    func testArrowDownLeavesOnlyTheSearchField() {
        let down: String = KeyCommandMonitor.downArrow
        XCTAssertTrue(KeyCommandMonitor.leavesSearch(characters: down, modifiers: [.numericPad, .function], isTyping: true))
        XCTAssertFalse(KeyCommandMonitor.leavesSearch(characters: down, modifiers: [.numericPad, .function], isTyping: false))
        XCTAssertFalse(KeyCommandMonitor.leavesSearch(characters: down, modifiers: [.function, .shift], isTyping: true))
        XCTAssertFalse(KeyCommandMonitor.leavesSearch(characters: down, modifiers: [.function, .command], isTyping: true))
        XCTAssertFalse(KeyCommandMonitor.leavesSearch(characters: "j", modifiers: [], isTyping: true))
    }

    /// Esc clears the search at once and asks for list focus.
    func testClearSearchCommand() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("x", [3])
        let model: AppModel = await makeModel(service)
        model.updateSearch("x")
        await model.searchTask?.value

        await model.perform(.clearSearch)

        XCTAssertEqual(model.searchText, "")
        XCTAssertEqual(model.list.source, .smart(.allInboxes))
        XCTAssertEqual(model.focusRequest, .list)
    }

    /// Search hits carry their mailbox: opening marks read, flags and archive
    /// go through it. Archive removes the hit; a star keeps it.
    func testActionsFromSearchUseTheRowsMailbox() async {
        let service: FakeMailService = makeService()
        service.setSearchHits("x", [3, 4])
        let model: AppModel = await makeModel(service)
        model.updateSearch("x")
        await model.searchTask?.value
        XCTAssertEqual(model.list.rows.first?.mailboxId, inbox)

        await model.open(3)
        XCTAssertEqual(service.message(3)?.isRead, true, "opening a hit marks it read through its mailbox")

        XCTAssertTrue(model.canPerform(.toggleStar))
        await model.perform(.toggleStar)
        XCTAssertEqual(service.message(3)?.isStarred, true)
        XCTAssertEqual(model.list.rows.map(\.id), [3, 4], "a flag change keeps the hit")

        XCTAssertTrue(model.canPerform(.archive))
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 4, 5])
        XCTAssertEqual(model.list.rows.map(\.id), [4], "archive removes the hit from the results")
        XCTAssertEqual(model.list.selectedID, 4)
        XCTAssertNil(model.notice)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A row without a mailbox cannot be acted on and the notice says why.
    func testRowWithoutMailboxDisablesActions() async {
        let service: FakeMailService = makeService()
        service.addMessages([99], to: 77)  // a mailbox the account does not list
        service.setSearchHits("orphan", [99])
        let model: AppModel = await makeModel(service)
        model.updateSearch("orphan")
        await model.searchTask?.value
        // The fake names mailbox 77; drop it to stand for a message without a confirmed copy.
        XCTAssertNotNil(model.list.rows.first)
        await model.open(99)
        model.list.update(99) { $0.mailboxId = nil }

        XCTAssertFalse(model.canPerform(.archive))
        await model.perform(.archive)
        XCTAssertEqual(model.notice, AppModel.noMailboxForActions)
    }

    /// Rows load in windows: the first window, then more as the user nears the end.
    func testWindowedLoadingAppends() async {
        let service: FakeMailService = makeService(count: 5)
        let model: AppModel = await makeModel(service, pageSize: 2)

        XCTAssertEqual(model.list.rows.map(\.id), [1, 2])
        XCTAssertFalse(model.list.reachedEnd)

        await model.rowAppeared(2)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4])

        await model.list.loadMore()
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertTrue(model.list.reachedEnd)

        let callsBefore: Int = service.calls.filter { $0 == "messages" }.count
        await model.list.loadMore()
        XCTAssertEqual(service.calls.filter { $0 == "messages" }.count, callsBefore, "no fetch past the end")
    }

    /// `j` near the end of the loaded rows fetches the next window.
    func testSteppingNearTheEndLoadsMore() async {
        let model: AppModel = await makeModel(makeService(count: 4), pageSize: 2)
        await model.perform(.next)
        await model.perform(.next)
        XCTAssertEqual(model.list.selectedID, 2)
        XCTAssertEqual(model.list.rows.count, 4)
        await model.perform(.next)
        XCTAssertEqual(model.list.selectedID, 3)
    }

    /// A sync failure appears in the status line with the right text, and the
    /// password comes from the injected lookup.
    func testSyncErrorShowsInStatus() async {
        let service: FakeMailService = makeService()
        service.failSync(with: RimuError.Login(message: "bad password"), for: 1)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero
        )
        await model.loadInitialState()

        await model.perform(.sync)

        XCTAssertEqual(model.sync.status, .failed(.signIn))
        XCTAssertEqual(model.sync.status.text, "Sign-in failed")
        XCTAssertEqual(service.syncPasswords[1], "secret")
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// "Receive Mail" (the old "Sync Now") starts a round and asks the live
    /// connection to check now; it stays available whenever an account can sync.
    func testReceiveMailSyncsAndAsksTheLiveConnectionToCheckNow() async {
        let service: FakeMailService = makeService()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        await model.prepareLiveMail()
        XCTAssertEqual(MailCommand.sync.title, "Receive Mail")
        XCTAssertTrue(model.canPerform(.sync))
        let syncsBefore: Int = service.calls.filter { $0 == "sync" }.count

        await model.perform(.sync)

        XCTAssertEqual(service.refreshedPushes, [1])
        XCTAssertEqual(service.calls.filter { $0 == "sync" }.count, syncsBefore + 1)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// Without accounts nothing is selected and the list is empty.
    func testNoAccounts() async {
        let model: AppModel = await makeModel(FakeMailService())
        XCTAssertTrue(model.sidebar.hasLoaded)
        XCTAssertTrue(model.sidebar.sections.isEmpty)
        XCTAssertEqual(model.list.source, .none)
        XCTAssertFalse(model.canPerform(.sync))
    }
}

/// A sleep stand-in that returns once the test opens it.
actor SleepGate {
    /// Continuations of callers waiting for the gate.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Whether the gate is open.
    private var isOpen: Bool = false

    /// Wait until the gate opens (returns at once if it is open).
    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Open the gate and release every waiter.
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
