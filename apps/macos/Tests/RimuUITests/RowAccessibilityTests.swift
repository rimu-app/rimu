import AppKit
import SwiftUI
import XCTest

@testable import RimuCore
@testable import RimuUI

/// What VoiceOver reads for list rows and the actions a row offers.
@MainActor
final class RowAccessibilityTests: XCTestCase {
    /// A fixed "now" for dates.
    private let now: Date = Date(timeIntervalSince1970: 1_700_000_000)

    /// A row with every part present.
    ///
    /// - Returns: An unread, starred conversation of three with an attachment, answered and forwarded.
    private func fullRow() -> MessageRow {
        var row: MessageRow = FakeMailService.row(id: 1, read: false)
        row.fromName = "Ann Lee"
        row.subject = "Lunch"
        row.preview = "See you at noon"
        row.threadCount = 3
        row.isStarred = true
        row.hasAttachments = true
        row.isAnswered = true
        row.isForwarded = true
        return row
    }

    // MARK: Labels

    /// Every part, in order: unread, sender, subject, count, preview, date, starred, answered, forwarded, attachments, account.
    func testLabelHasEveryPartInOrder() {
        let row: MessageRow = fullRow()
        let date: String = MessageFormatting.listDate(row.date, now: now)
        XCTAssertEqual(
            RowAccessibility.label(for: row, account: "Work", now: now),
            "Unread, Ann Lee, Lunch, 3 messages, See you at noon, \(date), Starred, Answered, Forwarded, Has attachments, Work")
    }

    /// A read single message with no preview, no account icon and no flags has only what it shows.
    func testLabelLeavesOutEmptyParts() {
        var row: MessageRow = FakeMailService.row(id: 2, read: true)
        row.preview = "  "
        let date: String = MessageFormatting.listDate(row.date, now: now)
        XCTAssertEqual(RowAccessibility.label(for: row, account: nil, now: now), "Sender 2, Subject 2, \(date)")
    }

    /// With snippets off the preview is not read; a search snippet is read in place of the preview.
    func testLabelPreviewFollowsTheRow() {
        var row: MessageRow = FakeMailService.row(id: 3, read: true)
        XCTAssertFalse(RowAccessibility.label(for: row, account: nil, showsPreview: false, now: now).contains("Preview 3"))
        row.snippet = [SnippetPart(text: "the ", highlighted: false), SnippetPart(text: "match", highlighted: true)]
        let label: String = RowAccessibility.label(for: row, account: nil, now: now)
        XCTAssertTrue(label.contains("the match"))
        XCTAssertFalse(label.contains("Preview 3"))
    }

    /// A snoozed row reads "Until …" and a returned one "Returned …" where the date was.
    func testLabelSnoozedAndReturned() throws {
        var row: MessageRow = FakeMailService.row(id: 4, read: true)
        let date: String = MessageFormatting.listDate(row.date, now: now)
        row.snoozedUntil = 1_700_100_000
        let until: String = try XCTUnwrap(SnoozeText.rowTime(of: row, now: now))
        XCTAssertTrue(until.hasPrefix("Until "))
        XCTAssertEqual(RowAccessibility.label(for: row, account: nil, now: now), "Sender 4, Subject 4, Preview 4, \(until)")
        row.snoozedUntil = nil
        row.returnedAt = 1_699_990_000
        let returned: String = try XCTUnwrap(SnoozeText.rowTime(of: row, now: now))
        XCTAssertTrue(returned.hasPrefix("Returned "))
        let label: String = RowAccessibility.label(for: row, account: nil, now: now)
        XCTAssertTrue(label.hasSuffix(returned))
        XCTAssertFalse(label.contains(date))
    }

    /// A child row: unread, "Draft" or the sender, the preview, the time.
    func testChildLabel() {
        let message: MessageRow = FakeMailService.row(id: 5, read: false)
        let date: String = MessageFormatting.listDate(message.date, now: now)
        XCTAssertEqual(
            RowAccessibility.childLabel(for: message, sender: .sender("You"), now: now), "Unread, You, Preview 5, \(date)")
        XCTAssertEqual(
            RowAccessibility.childLabel(for: message, sender: .draft, now: now), "Unread, Draft, Preview 5, \(date)")
    }

    /// An Outbox row: recipient, subject (or "(no subject)"), status, account, time.
    func testOutboxLabel() {
        let entry: OutboxEntry = OutboxEntry(
            id: 1, accountId: 1, fromAddress: "me@example.com", subject: "", recipients: ["a@x.example", "b@x.example"],
            status: .queued, error: nil, attempts: 0, queuedAt: 1_699_999_000, notBefore: 0, lastAttempt: nil)
        let date: String = MessageFormatting.listDate(entry.queuedAt, now: now)
        XCTAssertEqual(
            RowAccessibility.outboxLabel(for: entry, summary: nil, phase: .queued, account: "Work", now: now),
            "To: a@x.example +1, (no subject), Waiting to send, Work, \(date)")
    }

    /// The expansion value.
    func testExpansionValue() {
        XCTAssertEqual(RowAccessibility.expansionValue(true), "Expanded")
        XCTAssertEqual(RowAccessibility.expansionValue(false), "Collapsed")
        XCTAssertNil(RowAccessibility.expansionValue(nil))
    }

    // MARK: Actions

    /// One account with Inbox 10 (1…4) and Spam 11 (5, 6), a second with
    /// Inbox 20 (7) and no Spam folder, showing Inbox 10 with 1 open.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Spam", kind: .junk)
        service.addAccount(id: 2, email: "other@example.com")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4], to: 10)
        service.addMessages([5, 6], to: 11)
        service.addMessages([7], to: 20)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        await model.open(1)
        return (service, model)
    }

    /// An Inbox row offers Archive, Trash, Move to Spam, Star, Snooze and Mark as Read.
    func testInboxRowActions() async {
        let (_, model) = await makeApp()
        XCTAssertEqual(
            model.rowAccessibilityActions(for: .conversation(3)), [.archive, .trash, .spam, .star, .snooze, .markRead])
        XCTAssertEqual(
            model.rowAccessibilityActions(for: .conversation(3)).map(\.title),
            ["Archive", "Move to Trash", "Move to Spam", "Star", "Snooze", "Mark as Read"])
        XCTAssertEqual(model.rowAccessibilityActions(for: .conversation(999)), [])
    }

    /// A Spam row offers Not Spam and no Snooze (only Inbox conversations can be snoozed).
    func testSpamRowActions() async {
        let (_, model) = await makeApp()
        await model.selectMailbox(11)
        XCTAssertEqual(model.rowAccessibilityActions(for: .conversation(5)), [.archive, .trash, .notSpam, .star, .markRead])
    }

    /// An account without a Spam folder leaves Move to Spam out.
    func testNoSpamFolderLeavesSpamOut() async {
        let (_, model) = await makeApp()
        await model.selectMailbox(20)
        XCTAssertFalse(model.rowAccessibilityActions(for: .conversation(7)).contains(.spam))
    }

    /// An action on a row that is not open acts on that row only; the cursor stays.
    func testActionOnAnotherRow() async {
        let (service, model) = await makeApp()
        await model.performRowAccessibilityAction(.archive, on: .conversation(3), at: .zero)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 4])
        XCTAssertEqual(model.list.selectedID, 1)
        await model.performRowAccessibilityAction(.star, on: .conversation(4), at: .zero)
        XCTAssertEqual(model.list.rows.first { $0.id == 4 }?.isStarred, true)
        XCTAssertEqual(model.list.rows.first { $0.id == 1 }?.isStarred, false)
    }

    /// A row inside a multiple selection acts alone, not on the whole selection.
    func testActionOnASelectedRowActsAlone() async {
        let (service, model) = await makeApp()
        await model.selectRange(to: 3)
        await model.performRowAccessibilityAction(.trash, on: .conversation(2), at: .zero)
        XCTAssertEqual(service.ids(in: 10), [1, 3, 4])
    }

    /// An action the row does not offer does nothing.
    func testDisabledActionDoesNothing() async {
        let (service, model) = await makeApp()
        await model.performRowAccessibilityAction(.notSpam, on: .conversation(3), at: .zero)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4])
        XCTAssertNil(model.rowMenu)
    }

    /// Snooze opens the Snooze menu for that row.
    func testSnoozeOpensThePicker() async {
        let (_, model) = await makeApp()
        await model.performRowAccessibilityAction(.snooze, on: .conversation(3), at: CGPoint(x: 40, y: 80))
        XCTAssertNotNil(model.snoozePicker)
    }

    /// The default action opens the row as a click does.
    func testActivateOpensTheRow() async {
        let (_, model) = await makeApp()
        await model.activateRow(.conversation(3))
        XCTAssertEqual(model.list.selectedID, 3)
        XCTAssertEqual(model.reader.state.row?.id, 3)
    }

    /// The menu point is 16 in from the row's leading edge, at its middle, top-left origin.
    func testMenuPoint() {
        let point: CGPoint = RowAnchor.menuPoint(
            rowInWindow: CGRect(x: 200, y: 300, width: 300, height: 76), contentHeight: 800)
        XCTAssertEqual(point, CGPoint(x: 216, y: 800 - 338))
    }

    // MARK: Hosted

    /// A hosted row is one element with the composed label, the button trait and no inner fragments.
    func testHostedRowIsOneLabelledElement() throws {
        _ = NSApplication.shared
        let row: MessageRow = fullRow()
        let host: NSHostingView = NSHostingView(
            rootView: MessageRowView(row: row, isSelected: false, accountIndex: 0, accountName: "Work")
                .frame(width: 360))
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let expected: String = RowAccessibility.label(for: row, account: "Work")
        let elements: [NSObject] = Self.descendants(of: host)
        let labelled: [NSObject] = elements.filter { Self.label(of: $0) == expected }
        try XCTSkipIf(elements.isEmpty, "the hosting view exposes no accessibility tree here")
        XCTAssertEqual(labelled.count, 1, "labels: \(elements.compactMap { Self.label(of: $0) })")
        XCTAssertFalse(elements.contains { Self.label(of: $0) == "Starred" }, "an inner fragment is still read")
        XCTAssertEqual((labelled.first as? NSAccessibilityProtocol)?.accessibilityRole(), .button)
    }

    /// The list's actions land on the row's one element: its named actions and its expansion value.
    func testHostedRowCarriesTheActions() async throws {
        let (_, model) = await makeApp()
        let row: MessageRow = try XCTUnwrap(model.list.rows.first { $0.id == 3 })
        let host: NSHostingView = NSHostingView(
            rootView: MessageRowView(row: row, isSelected: false, accountIndex: nil)
                .rowAccessibilityActions(model: model, subject: .conversation(3), isExpanded: false) {}
                .frame(width: 360))
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let expected: String = RowAccessibility.label(for: row, account: nil)
        let elements: [NSObject] = Self.descendants(of: host)
        try XCTSkipIf(elements.isEmpty, "the hosting view exposes no accessibility tree here")
        let element: NSAccessibilityProtocol = try XCTUnwrap(
            elements.first { Self.label(of: $0) == expected } as? NSAccessibilityProtocol)
        let names: [String] = (element.accessibilityCustomActions() ?? []).map(\.name)
        XCTAssertEqual(names, ["Expand", "Archive", "Move to Trash", "Move to Spam", "Star", "Snooze", "Mark as Read"])
        XCTAssertEqual(element.accessibilityValue() as? String, "Collapsed")
    }

    /// The label of an accessibility element.
    ///
    /// - Parameter element: The element.
    /// - Returns: Its label, else its title.
    private static func label(of element: NSObject) -> String? {
        guard let element = element as? NSAccessibilityProtocol else {
            return nil
        }
        return element.accessibilityLabel() ?? element.accessibilityTitle()
    }

    /// Every accessibility element under an element.
    ///
    /// - Parameter element: The root.
    /// - Returns: The elements, depth first.
    private static func descendants(of element: NSObject) -> [NSObject] {
        let children: [NSObject] = ((element as? NSAccessibilityProtocol)?.accessibilityChildren() ?? [])
            .compactMap { $0 as? NSObject }
        return children + children.flatMap { descendants(of: $0) }
    }
}
