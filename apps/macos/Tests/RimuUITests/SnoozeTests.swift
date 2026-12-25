import XCTest

@testable import RimuCore
@testable import RimuUI

/// "Snooze" and "Unsnooze": the command, its menu, the Snoozed mailbox, the bars and the return.
@MainActor
final class SnoozeTests: XCTestCase {
    /// The first account's Inbox.
    private let inbox: Int64 = 10
    /// Its Spam folder.
    private let spam: Int64 = 11
    /// A fixed "now": Tuesday 1 December 2026, 09:30 UTC.
    private let now: Date = Date(timeIntervalSince1970: 1_796_117_400)

    /// A fake with four Inbox messages and one in Spam.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: spam, accountID: 1, name: "Spam", kind: .junk)
        service.addMessages([1, 2, 3, 4], to: inbox)
        service.addMessages([5], to: spam)
        return service
    }

    /// Build a model over a fake, showing All inboxes.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.select(.smart(.allInboxes))
        return model
    }

    /// The Snoozed mailbox's total, as the sidebar read it.
    ///
    /// - Parameter model: The model.
    /// - Returns: The count.
    private func snoozedCount(_ model: AppModel) -> UInt32? {
        model.sidebar.smart.first { $0.kind == .snoozed }?.total
    }

    // MARK: Snooze

    /// The command opens the menu; a chosen time hides the conversation, shows it in Snoozed and offers Undo.
    func testSnoozeHidesTheConversationUntilItsTime() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(2)
        XCTAssertEqual(model.snoozeTitle, "Snooze")
        XCTAssertTrue(model.canPerform(.snooze))

        await model.perform(.snooze)
        XCTAssertEqual(model.snoozePicker?.rows.map(\.id), [2])
        XCTAssertEqual(model.snoozePicker?.place, .window, "no button on screen in a test")
        XCTAssertTrue(service.snoozedThreads.isEmpty, "nothing before a time is chosen")

        // The model's timer goes by the real clock.
        let until: Date = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86_400).rounded())
        await model.chooseSnooze(until: until)

        XCTAssertNil(model.snoozePicker)
        XCTAssertEqual(service.snoozedThreads, [2: Int64(until.timeIntervalSince1970)])
        XCTAssertEqual(model.list.rows.map(\.id), [1, 3, 4])
        XCTAssertEqual(model.list.selectedID, 1, "another conversation opens (the unread one above, as after Archive)")
        XCTAssertEqual(snoozedCount(model), 1)
        XCTAssertEqual(model.undo.offer?.kind, .snooze(threadIDs: [2]))
        XCTAssertTrue(model.undo.offer?.label.hasPrefix("Snoozed until ") ?? false)
        XCTAssertNotNil(model.dueTimer.armedFor, "the timer waits for the return")

        await model.perform(.undo)
        XCTAssertTrue(service.snoozedThreads.isEmpty)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(snoozedCount(model), 0)
    }

    /// Closing the menu snoozes nothing.
    func testClosingTheMenuDoesNothing() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.perform(.snooze)
        model.closeSnoozePicker()
        XCTAssertNil(model.snoozePicker)
        XCTAssertFalse(service.calls.contains("snoozeThread"))
        await model.chooseSnooze(until: now)
        XCTAssertFalse(service.calls.contains("snoozeThread"), "no menu, no snooze")
    }

    /// Several selected conversations are snoozed together.
    func testASelectionIsSnoozedTogether() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        await model.perform(.toggleSelection)
        await model.perform(.extendSelectionDown)
        await model.perform(.snooze)
        XCTAssertEqual(model.snoozePicker?.rows.map(\.id), [1, 2])

        await model.chooseSnooze(until: Date().addingTimeInterval(3600))

        XCTAssertEqual(Set(service.snoozedThreads.keys), [1, 2])
        XCTAssertEqual(model.list.rows.map(\.id), [3, 4])
        XCTAssertTrue(model.undo.offer?.label.hasPrefix("Snoozed 2 conversations until ") ?? false)
        XCTAssertTrue(model.list.multi.ids.isEmpty)
    }

    /// Outside an Inbox the command is disabled.
    func testOnlyInboxMailCanBeSnoozed() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: spam))
        await model.open(5)
        XCTAssertFalse(model.canPerform(.snooze))
        XCTAssertEqual(model.unavailableReason(.snooze), "Only conversations in an Inbox can be snoozed")
        await model.perform(.snooze)
        XCTAssertNil(model.snoozePicker)

        var inInbox: MessageRow = FakeMailService.row(id: 1, read: true)
        inInbox.mailboxId = inbox
        var inSpam: MessageRow = FakeMailService.row(id: 5, read: true)
        inSpam.mailboxId = spam
        var snoozed: MessageRow = inInbox
        snoozed.snoozedUntil = 1
        let sections: [AccountSection] = model.sidebar.sections
        XCTAssertTrue(SnoozeAction.resolve(rows: [inInbox], in: sections) == (.snooze, true))
        XCTAssertTrue(SnoozeAction.resolve(rows: [inInbox, inSpam], in: sections) == (.snooze, false), "a mixed selection")
        XCTAssertTrue(SnoozeAction.resolve(rows: [snoozed], in: sections) == (.unsnooze, true))
        XCTAssertTrue(SnoozeAction.resolve(rows: [snoozed, inInbox], in: sections) == (.snooze, false))
        XCTAssertTrue(SnoozeAction.resolve(rows: [], in: sections) == (.snooze, false))
        XCTAssertTrue(SnoozeAction.resolve(rows: [FakeMailService.row(id: 9, read: true)], in: sections) == (.snooze, false))
    }

    // MARK: Unsnooze

    /// In Snoozed the command reads "Unsnooze" and brings the conversation back at once; Undo snoozes it again.
    func testUnsnoozeBringsItBackAndUndoSnoozesAgain() async throws {
        let service: FakeMailService = makeService()
        try service.snoozeThread(threadId: 3, until: 1_900_000_000)
        let model: AppModel = await makeModel(service)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 4])
        await model.select(.smart(.snoozed))
        XCTAssertEqual(model.list.rows.map(\.id), [3])
        XCTAssertEqual(model.list.rows.first?.snoozedUntil, 1_900_000_000)
        await model.open(3)
        XCTAssertEqual(model.snoozeTitle, "Unsnooze")
        XCTAssertEqual(model.currentTitle(of: .snooze), "Unsnooze")

        await model.perform(.snooze)

        XCTAssertNil(model.snoozePicker, "no menu for Unsnooze")
        XCTAssertTrue(service.snoozedThreads.isEmpty)
        XCTAssertTrue(model.list.rows.isEmpty)
        XCTAssertEqual(model.undo.offer?.label, "Moved back to Inbox")
        XCTAssertEqual(model.undo.offer?.kind, .unsnooze([SnoozeRecord(threadID: 3, until: 1_900_000_000)]))

        await model.perform(.undo)
        XCTAssertEqual(service.snoozedThreads, [3: 1_900_000_000])
    }

    // MARK: Return

    /// At its time the conversation is back, marked "Returned", and opening it clears the mark.
    func testADueConversationReturnsAndOpeningClearsTheMark() async throws {
        let service: FakeMailService = makeService()
        try service.snoozeThread(threadId: 2, until: 1_800_000_000)
        try service.snoozeThread(threadId: 4, until: 1_900_000_000)
        let model: AppModel = await makeModel(service)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 3])

        service.setSnoozeClock(1_800_000_050)
        await model.armDueTimer()

        XCTAssertEqual(service.snoozedThreads, [4: 1_900_000_000], "only the due one came back")
        XCTAssertEqual(model.list.rows.map(\.id), [1, 2, 3])
        XCTAssertEqual(model.list.rows.first { $0.id == 2 }?.returnedAt, 1_800_000_050)
        XCTAssertEqual(model.dueTimer.armedFor, Date(timeIntervalSince1970: 1_900_000_000.2), "waiting for the next one")

        await model.open(2)
        XCTAssertTrue(service.returnedMarks.isEmpty)
        XCTAssertNil(model.list.rows.first { $0.id == 2 }?.returnedAt)
    }

    // MARK: Wording, menus and keys

    /// The bars and the row's time.
    func testWording() {
        let until: Date = now.addingTimeInterval(4 * 3600)
        XCTAssertTrue(SnoozeText.snoozed(count: 1, until: until, now: now).hasPrefix("Snoozed until "))
        XCTAssertTrue(SnoozeText.snoozed(count: 3, until: until, now: now).hasPrefix("Snoozed 3 conversations until "))
        XCTAssertEqual(SnoozeText.unsnoozed(count: 1), "Moved back to Inbox")
        XCTAssertEqual(SnoozeText.unsnoozed(count: 2), "Moved 2 conversations back to Inbox")
        var row: MessageRow = FakeMailService.row(id: 1, read: true)
        XCTAssertNil(SnoozeText.rowTime(of: row, now: now))
        row.snoozedUntil = Int64(until.timeIntervalSince1970)
        XCTAssertEqual(SnoozeText.rowTime(of: row, now: now), "Until \(LaterTimes.label(until, now: now))")
        row.snoozedUntil = nil
        row.returnedAt = Int64(now.timeIntervalSince1970)
        XCTAssertEqual(SnoozeText.rowTime(of: row, now: now), "Returned \(LaterTimes.label(now, now: now))")
        XCTAssertEqual(SmartMailboxText.title(of: .snoozed), "Snoozed")
        XCTAssertEqual(SmartMailboxText.icon(of: .snoozed), .clock)
        XCTAssertEqual(LaterPurpose.snooze.pickButton, "Snooze")
        XCTAssertEqual(LaterPurpose.sendLater.pickButton, "Schedule")
        XCTAssertNil(LaterPurpose.snooze.note)
        XCTAssertEqual(LaterPurpose.sendLater.note, "Sends only while Rimu is open")
    }

    /// The row menus have Snooze after the Spam line, and choosing it opens the menu at the click.
    func testRowMenus() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let entries: [RowMenuEntry] = RowMenu.conversation(isRead: true, isStarred: false, usesLabels: false)
        let spamAt: Int? = entries.firstIndex(of: .item(.spam, enabled: true))
        XCTAssertEqual(spamAt.map { entries[$0 + 1] }, .item(.snooze, enabled: true))
        let off: [RowMenuEntry] = RowMenu.conversation(
            isRead: true, isStarred: false, usesLabels: false, snooze: .unsnooze, snoozeEnabled: false)
        XCTAssertTrue(off.contains(.item(.unsnooze, enabled: false)))
        XCTAssertEqual(RowMenuItem.snooze.title, "Snooze")
        XCTAssertEqual(RowMenuItem.unsnooze.title, "Unsnooze")
        XCTAssertEqual(RowMenuItem.snooze.key(in: .gmail), "B")

        model.openRowMenu(.conversation(3), at: CGPoint(x: 40, y: 50))
        await model.chooseRowMenu(.snooze)
        XCTAssertEqual(model.snoozePicker?.rows.map(\.id), [3])
        XCTAssertEqual(model.snoozePicker?.place, .point(CGPoint(x: 40, y: 50)))

        await model.select(.mailbox(id: spam))
        model.openRowMenu(.conversation(5), at: CGPoint(x: 10, y: 10))
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.snooze, enabled: false)) ?? false)
    }

    /// `b` with the Gmail keys, Control-B with the others; the command is in the Message menu's group and has a shortcut row.
    func testKeysAndPlaces() {
        XCTAssertEqual(KeyboardMap.command(characters: "b", hasCommandLikeModifier: false), .snooze)
        XCTAssertEqual(MailCommand.snooze.shortcutLabel(in: .gmail), "B")
        for preset in [KeymapPreset.appleMail, .outlook] {
            XCTAssertEqual(Keymap.chords(for: .snooze, in: preset), [KeyChord(key: "b", modifiers: .control)])
            XCTAssertEqual(Keymap.command(for: KeyChord(key: "b", modifiers: .control), in: preset), .snooze)
        }
        XCTAssertEqual(MailCommand.snooze.title, "Snooze")
        XCTAssertEqual(MailCommand.snooze.icon, .clock)
        XCTAssertEqual(MailCommand.snooze.group, MailCommand.spam.group)
        for preset in KeymapPreset.allCases {
            let rows: [ShortcutRow] = ShortcutTable.groups(for: preset).flatMap(\.rows)
            XCTAssertTrue(rows.contains { $0.label == "Snooze / Unsnooze" }, "\(preset)")
        }
    }

    /// A returned conversation is under the day it came back; Snoozed has no day headings.
    func testDayHeadings() {
        var old: MessageRow = FakeMailService.row(id: 1, read: true)
        old.date = Int64(now.timeIntervalSince1970) - 20 * 86_400
        old.returnedAt = Int64(now.timeIntervalSince1970) - 60
        var fresh: MessageRow = FakeMailService.row(id: 2, read: true)
        fresh.date = Int64(now.timeIntervalSince1970) - 120
        let inbox: [MessageGroup] = MessageGroup.forList([old, fresh], source: .smart(.allInboxes), byDay: true, now: now)
        XCTAssertEqual(inbox.map(\.title), ["Today"])
        XCTAssertEqual(inbox.first?.rows.map(\.id), [1, 2])
        old.returnedAt = nil
        old.snoozedUntil = Int64(now.timeIntervalSince1970) + 86_400
        let snoozed: [MessageGroup] = MessageGroup.forList([old], source: .smart(.snoozed), byDay: true, now: now)
        XCTAssertEqual(snoozed.map(\.title), [nil])
    }

    /// Where the menu goes: under the button, at a click, or centred; always inside the window.
    func testMenuPlacement() {
        let window: CGRect = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let size: CGSize = CGSize(width: 228, height: 159)
        let button: CGRect = CGRect(x: 900, y: 76, width: 28, height: 28)
        XCTAssertEqual(
            SnoozePickerOverlay.origin(place: .toolbar, button: button, size: size, in: window), CGPoint(x: 700, y: 110))
        XCTAssertEqual(
            SnoozePickerOverlay.origin(place: .point(CGPoint(x: 950, y: 690)), button: nil, size: size, in: window),
            CGPoint(x: 764, y: 533), "kept inside")
        XCTAssertEqual(SnoozePickerOverlay.origin(place: .window, button: nil, size: size, in: window), CGPoint(x: 386, y: 120))
        let menu: CGSize = LaterPicker.size(of: .menu, purpose: .snooze, now: Date(timeIntervalSince1970: 1_796_117_400))
        XCTAssertEqual(menu.width, 228)
    }
}
