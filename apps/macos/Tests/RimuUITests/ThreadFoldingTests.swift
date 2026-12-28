import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Folding earlier messages of long threads (Figma "Reading view" 11:581,
/// row "Older messages" 11:915; unfolded 135:11303).
@MainActor
final class ThreadFoldingTests: XCTestCase {
    // MARK: The rule

    /// Items of a thread, oldest first.
    ///
    /// - Parameter unread: The ids that are unread.
    /// - Parameter count: How many messages (ids 1…count, oldest first).
    /// - Returns: The items.
    private func items(_ count: Int, unread: Set<UInt64> = []) -> [ThreadFolding.Item] {
        (1...UInt64(count)).map { ThreadFolding.Item(id: $0, isRead: !unread.contains($0)) }
    }

    /// More than three read messages before the newest: all but the one just
    /// before it fold; three or fewer stay as collapsed rows.
    func testFoldsMoreThanThreeEarlier() {
        let five: ThreadFoldPlan = ThreadFolding.plan(items(5), opened: nil)
        XCTAssertEqual(five.folded, [1, 2, 3])
        XCTAssertEqual(five.collapsed, [4])
        XCTAssertEqual(five.expanded, [5])

        let four: ThreadFoldPlan = ThreadFolding.plan(items(4), opened: nil)
        XCTAssertEqual(four.folded, [])
        XCTAssertEqual(four.collapsed, [1, 2, 3])
        XCTAssertEqual(four.expanded, [4])

        let one: ThreadFoldPlan = ThreadFolding.plan(items(1), opened: nil)
        XCTAssertEqual(one, ThreadFoldPlan(folded: [], collapsed: [], expanded: [1]))
    }

    /// Unread messages are never folded: all of them expand, and only the
    /// read ones before the first unread fold.
    func testUnreadInTheMiddle() {
        let plan: ThreadFoldPlan = ThreadFolding.plan(items(7, unread: [5, 7]), opened: nil)
        XCTAssertEqual(plan.folded, [1, 2, 3])
        XCTAssertEqual(plan.collapsed, [4, 6])
        XCTAssertEqual(plan.expanded, [5, 7])

        let early: ThreadFoldPlan = ThreadFolding.plan(items(6, unread: [3]), opened: nil)
        XCTAssertEqual(early.folded, [], "only two read messages before the first unread")
        XCTAssertEqual(early.collapsed, [1, 2, 4, 5, 6])
        XCTAssertEqual(early.expanded, [3])
    }

    /// Every message unread: all expand, nothing folds.
    func testAllUnread() {
        let plan: ThreadFoldPlan = ThreadFolding.plan(items(6, unread: [1, 2, 3, 4, 5, 6]), opened: nil)
        XCTAssertEqual(plan, ThreadFoldPlan(folded: [], collapsed: [], expanded: [1, 2, 3, 4, 5, 6]))
    }

    /// Opened on a message: it expands and never folds; the read ones before
    /// it fold by the same rule (unread ones before it stop the fold); the
    /// ones after it are collapsed rows.
    func testOpenedOnAMessage() {
        let plan: ThreadFoldPlan = ThreadFolding.plan(items(7), opened: 6)
        XCTAssertEqual(plan.folded, [1, 2, 3, 4])
        XCTAssertEqual(plan.collapsed, [5, 7])
        XCTAssertEqual(plan.expanded, [6])

        let near: ThreadFoldPlan = ThreadFolding.plan(items(7), opened: 3)
        XCTAssertEqual(near.folded, [])
        XCTAssertEqual(near.collapsed, [1, 2, 4, 5, 6, 7])
        XCTAssertEqual(near.expanded, [3])

        let unreadBefore: ThreadFoldPlan = ThreadFolding.plan(items(7, unread: [5]), opened: 7)
        XCTAssertEqual(unreadBefore.folded, [1, 2, 3])
        XCTAssertEqual(unreadBefore.collapsed, [4, 5, 6])
        XCTAssertEqual(unreadBefore.expanded, [7])

        let missing: ThreadFoldPlan = ThreadFolding.plan(items(5), opened: 99)
        XCTAssertEqual(missing, ThreadFolding.plan(items(5), opened: nil), "an unknown message falls back")
    }

    // MARK: The summary

    /// US English in UTC.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    /// A message from a sender on a day.
    ///
    /// - Parameters:
    ///   - id: Message id.
    ///   - day: An ISO day at noon UTC.
    ///   - name: The sender's name.
    ///   - email: The sender's address.
    /// - Returns: The row.
    private func message(_ id: UInt64, _ day: String, _ name: String?, _ email: String?) -> MessageRow {
        var row: MessageRow = FakeMailService.row(id: id, read: true)
        row.date = ISO8601DateFormatter().date(from: "\(day)T12:00:00Z").map { Int64($0.timeIntervalSince1970) }
        row.fromName = name
        row.fromEmail = email
        return row
    }

    /// The text, the date range and the avatars of the most recent distinct senders.
    func testSummary() {
        let now: Date = ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z") ?? Date()
        let folded: [MessageRow] = [
            message(1, "2026-11-20", "Tomás Ruiz", "tomas@x.org"),
            message(2, "2026-11-21", "Gleb Vodovozov", "me@x.org"),
            message(3, "2026-11-22", "Tomás Ruiz", "TOMAS@x.org"),
            message(4, "2026-11-25", "Mira Chen", "mira@x.org"),
        ]
        let summary: FoldedMessagesSummary = FoldedMessagesSummary(
            folded: folded, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(summary.text, "4 earlier messages")
        XCTAssertEqual(plain(summary.dateRange), "Nov 20 – 25")
        XCTAssertEqual(summary.avatarInitials, ["MC", "TR", "GV"], "most recent distinct senders first")
        XCTAssertEqual(summary.avatarSenders.map(\.email), ["mira@x.org", "TOMAS@x.org", "me@x.org"], "the coloured avatars' senders")

        let accented: FoldedMessagesSummary = FoldedMessagesSummary(
            folded: [
                message(1, "2026-11-20", "Pat", "pat@bücher.example"), message(2, "2026-11-21", "R One", "rémi@x.org"),
                message(3, "2026-11-22", "R Two", "Rémi@x.org"), message(4, "2026-11-23", "Pat Q", "pat@xn--bcher-kva.example"),
            ], now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(
            accented.avatarSenders.map(\.email), ["pat@xn--bcher-kva.example", "Rémi@x.org", "rémi@x.org"], "one per mailbox")
        let named: FoldedMessagesSummary = FoldedMessagesSummary(
            folded: [
                message(1, "2026-11-20", "Cara Tan", nil), message(2, "2026-11-21", "Ben Lin", nil),
                message(3, "2026-11-22", "Élodie Martin", nil), message(4, "2026-11-23", "ÉLODIE Martin", nil),
            ], now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(named.avatarInitials, ["ÉM", "BL", "CT"], "names without addresses, in any case")

        let across: FoldedMessagesSummary = FoldedMessagesSummary(
            folded: [message(1, "2026-11-28", "A", nil), message(2, "2026-12-02", "B", nil), message(3, "2026-12-02", "C", nil)],
            now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(plain(across.dateRange), "Nov 28 – Dec 2")
        let oneDay: FoldedMessagesSummary = FoldedMessagesSummary(
            folded: [message(1, "2026-11-20", "A", nil), message(2, "2026-11-20", "B", nil), message(3, "2026-11-20", "C", nil)],
            now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(plain(oneDay.dateRange), "Nov 20")
        let lastYear: FoldedMessagesSummary = FoldedMessagesSummary(
            folded: [message(1, "2025-03-04", "A", nil), message(2, "2025-03-04", "B", nil), message(3, "2025-03-04", "C", nil)],
            now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(plain(lastYear.dateRange), "Mar 4, 2025")
    }

    /// Plain spaces in formatted dates (ICU may use thin ones).
    ///
    /// - Parameter text: Formatted text.
    /// - Returns: The text with thin and narrow spaces as plain spaces.
    private func plain(_ text: String?) -> String? {
        text.map { $0.replacingOccurrences(of: "\u{2009}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ") }
    }

    // MARK: The reader

    /// A thread of `count` messages in one inbox: ids 1…count, 1 the newest.
    ///
    /// - Parameters:
    ///   - count: Messages.
    ///   - unread: Ids that start unread.
    /// - Returns: The fake and the model with the conversation open.
    private func makeApp(_ count: UInt64, unread: Set<UInt64> = []) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for id in 1...count {
            service.addMessages([id], to: 10, read: !unread.contains(id))
        }
        service.setThread(Array(1...count), threadId: 100)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { true }, activateApp: {})
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return (service, model)
    }

    /// The reader folds on open; unfolding shows every message as a row.
    func testReaderFoldsAndUnfolds() async {
        let (_, model) = await makeApp(6)
        let reader: ReaderModel = model.reader
        XCTAssertEqual(reader.state.messages.map(\.id), [6, 5, 4, 3, 2, 1], "oldest first")
        XCTAssertEqual(reader.foldedIDs, [6, 5, 4, 3])
        XCTAssertEqual(reader.visibleMessages.map(\.id), [2, 1])
        XCTAssertEqual(reader.foldedMessages.map(\.id), [6, 5, 4, 3])
        XCTAssertEqual(reader.state.messages.filter(\.isExpanded).map(\.id), [1])

        reader.unfold()

        XCTAssertTrue(reader.foldedIDs.isEmpty)
        XCTAssertEqual(reader.visibleMessages.map(\.id), [6, 5, 4, 3, 2, 1])
    }

    /// Every unread message expands (and is marked read); read ones before the first unread fold.
    func testUnreadExpandOnOpen() async {
        let (service, model) = await makeApp(7, unread: [3, 1])
        XCTAssertEqual(model.reader.state.messages.filter(\.isExpanded).map(\.id), [3, 1])
        XCTAssertEqual(model.reader.foldedIDs, [7, 6, 5])
        XCTAssertEqual(service.message(3)?.isRead, true)
        XCTAssertEqual(service.message(1)?.isRead, true)
    }

    /// p from the first visible message unfolds and moves onto the last folded one.
    func testPreviousUnfolds() async {
        let (_, model) = await makeApp(6)
        await model.perform(.previousInThread)
        XCTAssertEqual(model.reader.focusedID, 2)
        XCTAssertEqual(model.reader.foldedIDs, [6, 5, 4, 3], "the collapsed one is visible: no unfold yet")
        await model.perform(.previousInThread)
        XCTAssertTrue(model.reader.foldedIDs.isEmpty)
        XCTAssertEqual(model.reader.focusedID, 3)
        XCTAssertTrue(model.reader.state.messages.first { $0.id == 3 }?.isExpanded ?? false)
    }

    /// A live refresh keeps what the user unfolded; a newly arrived unread
    /// message expands (the app is in front; `NotificationTests` has the other case).
    func testLiveRefresh() async {
        let (service, model) = await makeApp(6)
        model.reader.unfold()
        service.addMessages([7], to: 10)
        service.setThread([1, 2, 3, 4, 5, 6, 7], threadId: 100)

        await model.refreshLive()

        XCTAssertTrue(model.reader.foldedIDs.isEmpty, "not folded again")
        XCTAssertEqual(model.reader.state.messages.count, 7)
        XCTAssertTrue(model.reader.state.messages.first { $0.id == 7 }?.isExpanded ?? false, "the new unread message expands")
    }

    /// A live refresh while folded keeps the fold for the messages still there.
    func testLiveRefreshKeepsTheFold() async {
        let (_, model) = await makeApp(6)
        await model.refreshLive()
        XCTAssertEqual(model.reader.foldedIDs, [6, 5, 4, 3])
    }
}
