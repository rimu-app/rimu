import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The undo history: the last 20 undoable actions of this run, taken back
/// newest first with `z` / `⌘Z`; sends only within their window.
@MainActor
final class UndoHistoryTests: XCTestCase {
    /// A fixed start time.
    private let start: Date = Date(timeIntervalSince1970: 1_800_000_000)

    /// A move offer for a message.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - account: The account.
    /// - Returns: The offer.
    private func move(_ message: UInt64, account: Int64? = 1) -> UndoOffer {
        UndoOffer(kind: .move(.single(Int64(message)), messageID: message), label: "Archived", accountID: account)
    }

    /// A send offer.
    ///
    /// - Returns: The offer.
    private func send() -> UndoOffer {
        UndoOffer(kind: .send(outboxID: 7, draftID: UUID()), label: "Sending…", accountID: 1)
    }

    /// Take the newest action that can be undone, as Undo does.
    ///
    /// - Parameters:
    ///   - history: The history.
    ///   - time: The current time.
    /// - Returns: The action, if there is one.
    private func pop(from history: inout UndoHistory, at time: Date) -> UndoOffer? {
        history.dropExpired(now: time)
        let newest: UndoOffer? = history.newest(now: time)
        if let newest {
            history.remove(newest.id)
        }
        return newest
    }

    // MARK: The pure history

    /// Pushed entries come back newest first, one per pop.
    func testPushAndPopNewestFirst() {
        var history: UndoHistory = UndoHistory()
        let offers: [UndoOffer] = [move(1), move(2), move(3)]
        for offer in offers {
            history.push(offer, at: start)
        }
        XCTAssertEqual(history.newest(now: start), offers[2])
        XCTAssertEqual(pop(from: &history, at: start), offers[2])
        XCTAssertEqual(pop(from: &history, at: start), offers[1])
        XCTAssertEqual(pop(from: &history, at: start), offers[0])
        XCTAssertNil(pop(from: &history, at: start))
        XCTAssertNil(history.newest(now: start))
    }

    /// A 21st action drops the oldest.
    func testCapacity() {
        var history: UndoHistory = UndoHistory()
        let offers: [UndoOffer] = (1...21).map { move(UInt64($0)) }
        for offer in offers {
            history.push(offer, at: start)
        }
        XCTAssertEqual(history.entries.count, UndoHistory.capacity)
        XCTAssertEqual(history.entries.last?.offer, offers[1], "the first one went")
    }

    /// A send is undoable only within its window; after it, it is skipped
    /// and the action before it comes back.
    func testExpiredSendIsSkipped() {
        var history: UndoHistory = UndoHistory(sendWindow: 5)
        let older: UndoOffer = move(1)
        let sending: UndoOffer = send()
        history.push(older, at: start)
        history.push(sending, at: start.addingTimeInterval(1))
        XCTAssertEqual(history.newest(now: start.addingTimeInterval(5)), sending, "still within its window")
        XCTAssertEqual(history.newest(now: start.addingTimeInterval(6)), older)
        XCTAssertEqual(pop(from: &history, at: start.addingTimeInterval(6)), older)
        XCTAssertTrue(history.entries.isEmpty, "the expired send was dropped too")
    }

    /// Entries are removed by offer (the bar's Undo) and by account.
    func testRemoveByOfferAndAccount() {
        var history: UndoHistory = UndoHistory()
        let first: UndoOffer = move(1, account: 1)
        let second: UndoOffer = move(2, account: 2)
        let rule: UndoOffer = UndoOffer(kind: .remoteSender(address: "a@b.example"), label: "Removed a@b.example")
        history.push(first, at: start)
        history.push(second, at: start)
        history.push(rule, at: start)
        history.remove(second.id)
        XCTAssertEqual(history.entries.map(\.offer), [rule, first])
        history.removeAccount(1)
        XCTAssertEqual(history.entries.map(\.offer), [rule], "an entry without an account stays")
    }

    // MARK: In the app

    /// A clock the tests move.
    private final class Clock: @unchecked Sendable {
        /// The current time.
        var now: Date
        /// Create a clock.
        ///
        /// - Parameter now: The start.
        init(_ now: Date) {
            self.now = now
        }
    }

    /// A model over a fake with an inbox of messages 1…5 and an archive.
    ///
    /// - Parameter undo: The undo model.
    /// - Returns: The fake and the model.
    private func makeApp(undo: UndoModel) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages([1, 2, 3, 4, 5], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: undo
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// Three actions, then three undos take them back in reverse order.
    func testThreeActionsUndoneInReverse() async {
        let (service, model) = await makeApp(undo: UndoModel(window: .seconds(60)))
        await model.open(1)
        await model.perform(.toggleStar)
        await model.perform(.archive)
        XCTAssertEqual(model.list.selectedID, 2)
        await model.perform(.archive)
        XCTAssertEqual(service.ids(in: 10), [3, 4, 5])
        XCTAssertEqual(model.undo.offer?.accountID, 1, "offers know their account")

        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5])
        XCTAssertNil(model.undo.offer, "the bar went with the newest")
        XCTAssertTrue(model.canPerform(.undo), "older entries remain")
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5])
        XCTAssertEqual(service.message(1)?.isStarred, true)
        await model.perform(.undo)
        XCTAssertEqual(service.message(1)?.isStarred, false)
        XCTAssertFalse(model.canPerform(.undo))
        XCTAssertEqual(model.unavailableReason(.undo), "Nothing to undo")
    }

    /// The bar expiring leaves the history: ⌘Z still undoes.
    func testBarExpiryKeepsTheHistory() async {
        let undo: UndoModel = UndoModel(window: .seconds(5), sleep: { _ in })
        let (service, model) = await makeApp(undo: undo)
        await model.open(1)
        await model.perform(.archive)
        await undo.expiryTask?.value
        XCTAssertNil(undo.offer, "the bar is gone")
        XCTAssertTrue(model.canPerform(.undo))
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5])
    }

    /// An expired send is skipped and the action before it is undone.
    func testExpiredSendIsSkippedInTheApp() async {
        let clock: Clock = Clock(start)
        let undo: UndoModel = UndoModel(window: .seconds(60), now: { clock.now })
        let (service, model) = await makeApp(undo: undo)
        await model.open(1)
        await model.perform(.archive)
        undo.present(send())
        clock.now = start.addingTimeInterval(10)
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5])
        XCTAssertFalse(service.calls.contains("cancelSend"))
    }

    /// An undo the core rejects is dropped with the failure notice; the next press goes on.
    func testRejectedUndoIsDropped() async {
        let (service, model) = await makeApp(undo: UndoModel(window: .seconds(60)))
        await model.open(1)
        await model.perform(.archive)
        await model.open(2)
        await model.perform(.toggleStar)
        // The star's action is undone behind the app's back: the core then refuses it.
        if case .flag(.single(let actionID), _) = model.undo.offer?.kind {
            _ = try? service.undo(actionId: actionID)
        }
        await model.perform(.undo)
        XCTAssertNotNil(model.notice)
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5], "the archive before it was undone")
    }

    /// An undo that an error stops, with nothing undone, can be tried again,
    /// from the bar and from the keyboard, before what was done earlier.
    func testFailedUndoCanBeTriedAgain() async {
        let (service, model) = await makeApp(undo: UndoModel(window: .seconds(60)))
        await model.open(1)
        await model.perform(.toggleStar)
        await model.open(2)
        await model.perform(.archive)
        service.failUndo(RimuError.Storage(message: "database is locked"))
        await model.undoFromBar()
        XCTAssertEqual(model.notice, "Undo failed: database is locked")
        await model.perform(.undo)
        XCTAssertFalse(service.ids(in: 10).contains(2))
        service.failUndo(nil)
        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5])
        XCTAssertEqual(service.message(1)?.isStarred, true, "the archive came first")
        await model.perform(.undo)
        XCTAssertEqual(service.message(1)?.isStarred, false)
        XCTAssertNil(model.undo.newest)
    }

    /// Undo from the bar removes the entry, so ⌘Z does not undo it twice.
    func testBarUndoRemovesTheEntry() async {
        let (service, model) = await makeApp(undo: UndoModel(window: .seconds(60)))
        await model.open(1)
        await model.perform(.toggleStar)
        await model.open(2)
        await model.perform(.archive)
        await model.undoFromBar()
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5])
        XCTAssertEqual(service.message(1)?.isStarred, true)
        await model.perform(.undo)
        XCTAssertEqual(service.message(1)?.isStarred, false, "⌘Z went on to the star")
        XCTAssertEqual(service.calls.filter { $0 == "undo" }.count, 1, "the star, once")
        XCTAssertEqual(service.undoAllCalls.count, 1, "the archived conversation, once")
    }

    /// Removing an account drops its entries.
    func testRemovingAnAccountDropsItsEntries() async {
        let undo: UndoModel = UndoModel(window: .seconds(60))
        undo.present(move(1, account: 1))
        undo.present(move(2, account: 2))
        undo.forget(accountID: 2)
        XCTAssertNil(undo.offer, "the bar showed the removed account's action")
        XCTAssertEqual(undo.newest?.messageID, 1)
    }
}
