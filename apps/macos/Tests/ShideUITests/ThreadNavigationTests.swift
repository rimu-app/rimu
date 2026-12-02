import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// `n` / `p` in an open thread (Figma "Reading view, previous message
/// focused" 141:12272): one focused message, arriving expands a collapsed
/// message, leaving puts it back as it was.
@MainActor
final class ThreadNavigationTests: XCTestCase {
    /// A thread of `count` messages in one inbox, ids 1…count with 1 the
    /// newest, opened in the mailbox tab.
    ///
    /// - Parameter count: Messages.
    /// - Returns: The fake and the model.
    private func makeApp(_ count: UInt64) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for id in 1...count {
            service.addMessages([id], to: 10, read: true)
        }
        service.setThread(Array(1...count), threadId: 100)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return (service, model)
    }

    /// The expanded messages, oldest first.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Their ids.
    private func expanded(_ reader: ReaderModel) -> [UInt64] {
        reader.state.messages.filter(\.isExpanded).map(\.id)
    }

    /// A freshly opened thread focuses the message the opening rules expand,
    /// shows no focus bar, and replies go to the newest expanded message.
    func testFreshThread() async {
        let (_, model) = await makeApp(3)
        XCTAssertEqual(model.reader.focusedID, 1)
        XCTAssertFalse(model.reader.showsFocus)
        XCTAssertEqual(model.reader.replyTargetID, 1)
    }

    /// p then n returns the thread to exactly how it looked before.
    func testPreviousThenNextRestores() async {
        let (_, model) = await makeApp(3)
        let reader: ReaderModel = model.reader
        XCTAssertEqual(expanded(reader), [1])

        await model.perform(.previousInThread)
        XCTAssertEqual(reader.focusedID, 2)
        XCTAssertEqual(expanded(reader), [2, 1])
        XCTAssertTrue(reader.showsFocus)
        XCTAssertEqual(reader.replyTargetID, 2, "after n/p, replies go to the focused message")

        await model.perform(.nextInThread)
        XCTAssertEqual(reader.focusedID, 1)
        XCTAssertEqual(expanded(reader), [1], "the message p expanded folds back")
    }

    /// p, p, n, n: each message p expanded folds back when n leaves it.
    func testTwiceBackAndForth() async {
        let (_, model) = await makeApp(4)
        let reader: ReaderModel = model.reader
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        XCTAssertEqual(reader.focusedID, 3)
        XCTAssertEqual(expanded(reader), [3, 1], "leaving 2 folded it back")
        await model.perform(.nextInThread)
        XCTAssertEqual(reader.focusedID, 2)
        XCTAssertEqual(expanded(reader), [2, 1])
        await model.perform(.nextInThread)
        XCTAssertEqual(reader.focusedID, 1)
        XCTAssertEqual(expanded(reader), [1])
    }

    /// p into the folded row opens it (all as collapsed rows) and focuses the
    /// last of them; it does not fold again while the thread is open.
    func testIntoTheFoldedRow() async {
        let (_, model) = await makeApp(6)
        let reader: ReaderModel = model.reader
        XCTAssertEqual(reader.foldedIDs, [6, 5, 4, 3])
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        XCTAssertTrue(reader.foldedIDs.isEmpty)
        XCTAssertEqual(reader.focusedID, 3)
        XCTAssertEqual(expanded(reader), [3, 1])
        await model.perform(.nextInThread)
        await model.perform(.nextInThread)
        XCTAssertEqual(expanded(reader), [1])
        XCTAssertTrue(reader.foldedIDs.isEmpty, "the row stays open")
    }

    /// A message expanded by a click counts as the user's: n/p leaving it keeps it open.
    func testClickThenNavigate() async {
        let (_, model) = await makeApp(3)
        let reader: ReaderModel = model.reader
        await model.expandMessage(3)
        XCTAssertEqual(reader.focusedID, 3)
        XCTAssertFalse(reader.showsFocus, "a click is not n/p")
        await model.perform(.nextInThread)
        XCTAssertEqual(reader.focusedID, 2)
        XCTAssertEqual(expanded(reader), [3, 2, 1], "3 was opened by a click and stays")
        await model.perform(.nextInThread)
        XCTAssertEqual(expanded(reader), [3, 1], "2 was opened by n and folds back")
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        XCTAssertEqual(reader.focusedID, 3)
        XCTAssertEqual(expanded(reader), [3, 1], "arriving on an expanded message changes nothing")
        await model.perform(.nextInThread)
        XCTAssertEqual(expanded(reader), [3, 2, 1])
    }

    /// At the first message p does nothing; at the last n does nothing.
    func testEnds() async {
        let (_, model) = await makeApp(2)
        let reader: ReaderModel = model.reader
        await model.perform(.nextInThread)
        XCTAssertEqual(reader.focusedID, 1)
        XCTAssertFalse(reader.showsFocus, "nothing happened")
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        XCTAssertEqual(reader.focusedID, 2)
        XCTAssertEqual(expanded(reader), [2, 1])
    }

    /// A live refresh keeps the focus where n/p put it.
    func testLiveRefreshKeepsTheFocus() async {
        let (service, model) = await makeApp(3)
        await model.perform(.previousInThread)
        service.addMessages([4], to: 10, read: false)
        service.setThread([1, 2, 3, 4], threadId: 100)
        await model.refreshLive()
        XCTAssertEqual(model.reader.focusedID, 2)
        XCTAssertTrue(model.reader.showsFocus)
        await model.perform(.nextInThread)
        XCTAssertEqual(model.reader.focusedID, 1)
        XCTAssertFalse(expanded(model.reader).contains(2), "still folds back after the refresh")
    }

    /// A message n/p expands is marked read; folding it back keeps it read.
    func testMarkReadOnArrival() async {
        let (service, model) = await makeApp(3)
        _ = try? service.setRead(mailboxId: 10, messageId: 2, read: false)
        model.reader.setRead([2], read: false)
        await model.perform(.previousInThread)
        XCTAssertEqual(service.message(2)?.isRead, true)
        await model.perform(.nextInThread)
        XCTAssertEqual(service.message(2)?.isRead, true)
    }

    /// Opening another conversation starts without the focus bar.
    func testReopenResetsTheBar() async {
        let (_, model) = await makeApp(3)
        await model.perform(.previousInThread)
        XCTAssertTrue(model.reader.showsFocus)
        await model.open(1)
        XCTAssertFalse(model.reader.showsFocus)
        XCTAssertEqual(model.reader.replyTargetID, 1)
    }

    /// Shift+P jumps to the first message, opening the folded row on the way;
    /// Shift+N jumps back to the last and folds what the jump expanded.
    func testJumpToFirstAndLast() async {
        let (_, model) = await makeApp(6)
        let reader: ReaderModel = model.reader
        XCTAssertEqual(reader.foldedIDs, [6, 5, 4, 3])

        await model.perform(.firstInThread)
        XCTAssertEqual(reader.focusedID, 6)
        XCTAssertTrue(reader.foldedIDs.isEmpty)
        XCTAssertEqual(expanded(reader), [6, 1])
        XCTAssertTrue(reader.showsFocus)
        XCTAssertEqual(reader.replyTargetID, 6)

        await model.perform(.lastInThread)
        XCTAssertEqual(reader.focusedID, 1)
        XCTAssertEqual(expanded(reader), [1], "the message the jump expanded folds back")
    }

    /// From the middle of a thread the jumps leave like n/p do: a message
    /// they expanded folds back.
    func testJumpFromTheMiddle() async {
        let (_, model) = await makeApp(4)
        let reader: ReaderModel = model.reader
        await model.perform(.previousInThread)
        await model.perform(.previousInThread)
        XCTAssertEqual(reader.focusedID, 3)
        await model.perform(.lastInThread)
        XCTAssertEqual(reader.focusedID, 1)
        XCTAssertEqual(expanded(reader), [1])
        await model.perform(.previousInThread)
        await model.perform(.firstInThread)
        XCTAssertEqual(reader.focusedID, 4)
        XCTAssertEqual(expanded(reader), [4, 1])
    }

    /// A jump to the end the focus is already on does nothing.
    func testJumpAtTheEnds() async {
        let (_, model) = await makeApp(3)
        let reader: ReaderModel = model.reader
        await model.perform(.lastInThread)
        XCTAssertEqual(reader.focusedID, 1)
        XCTAssertFalse(reader.showsFocus, "nothing happened")
        await model.perform(.firstInThread)
        await model.perform(.firstInThread)
        XCTAssertEqual(reader.focusedID, 3)
        XCTAssertEqual(expanded(reader), [3, 1])
    }

    /// A message a jump expands is marked read.
    func testJumpMarksRead() async {
        let (service, model) = await makeApp(3)
        _ = try? service.setRead(mailboxId: 10, messageId: 3, read: false)
        model.reader.setRead([3], read: false)
        await model.perform(.firstInThread)
        XCTAssertEqual(service.message(3)?.isRead, true)
    }

    /// Shift+N and Shift+P are the jump keys.
    func testJumpKeys() {
        XCTAssertEqual(KeyboardMap.command(characters: "N", hasCommandLikeModifier: false), .lastInThread)
        XCTAssertEqual(KeyboardMap.command(characters: "P", hasCommandLikeModifier: false), .firstInThread)
        XCTAssertNil(KeyboardMap.command(characters: "N", hasCommandLikeModifier: true))
    }
}
