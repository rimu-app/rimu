import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Telling that an accepted Undo had to be given up: its row in the Activity
/// log, the texts, and the toast whose "Details" opens that row.
@MainActor
final class LostUndoTests: XCTestCase {
    /// Counts as in the drawings.
    private let locale: Locale = Locale(identifier: "en_US")

    /// A model with two syncable accounts; the first has an Inbox, an Archive
    /// and two folders.
    ///
    /// - Parameter sleep: How an undo bar's time passes; by default it does not.
    /// - Returns: The fake and the model.
    private func makeApp(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addAccount(id: 2, email: "home@example.com", displayName: "Home")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archived mail", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Travel", kind: .folder)
        service.addMailbox(id: 13, accountID: 1, name: "Clients/Acme", kind: .folder)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60), sleep: sleep)
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// A message that was to go from Archive back to the Inbox, unless told otherwise.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - action: What was to happen.
    ///   - foundIn: The mailbox it is in.
    ///   - target: The mailbox it was to go to, or the label.
    ///   - name: The target's name on the server.
    /// - Returns: The lost Undo.
    private func lost(
        _ id: UInt64, _ action: LostUndoAction = .moveBack, foundIn: Int64? = 11, target: Int64? = 10,
        name: String = "INBOX"
    ) -> LostUndoInfo {
        LostUndoInfo(
            messageId: id, subject: "Subject \(id)", action: action, foundIn: foundIn, target: target, targetName: name)
    }

    /// A round's summary with nothing but lost Undos.
    ///
    /// - Parameter lost: The lost Undos.
    /// - Returns: The summary.
    private func round(_ lost: [LostUndoInfo]) -> SyncSummary {
        SyncSummary(
            sent: 0, sendFailures: 0, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0, lostUndos: lost)
    }

    /// The row of a group.
    ///
    /// - Parameters:
    ///   - action: What was to happen.
    ///   - target: The folder or label.
    ///   - foundIn: Where the messages are.
    ///   - subjects: Their subjects.
    /// - Returns: The entry of account "Work".
    private func entry(_ action: LostUndoAction, _ target: String, foundIn: String? = nil, _ subjects: [String])
        -> ActivityEntry
    {
        ActivityEvents.lostUndo(
            accountID: 1, accountName: "Work",
            group: LostUndoGroup(action: action, target: target, foundIn: foundIn, subjects: subjects),
            now: Date(timeIntervalSince1970: 1_796_000_000), locale: locale)
    }

    // MARK: Texts

    /// The row says what did not happen, for one message and for several.
    func testTexts() {
        XCTAssertEqual(entry(.moveBack, "Inbox", ["A"]).text, "Couldn't move 1 message back to Inbox")
        XCTAssertEqual(entry(.moveBack, "Inbox", ["A", "B"]).text, "Couldn't move 2 messages back to Inbox")
        XCTAssertEqual(entry(.removeLabel, "Travel", ["A"]).text, "Couldn't remove label Travel from 1 message")
        XCTAssertEqual(entry(.removeLabel, "Travel", ["A", "B"]).text, "Couldn't remove label Travel from 2 messages")
        XCTAssertEqual(entry(.addLabel, "Invoices", ["A"]).text, "Couldn't add label Invoices back to 1 message")
        XCTAssertEqual(
            entry(.addLabel, "Invoices", Array(repeating: "A", count: 1200)).text,
            "Couldn't add label Invoices back to 1,200 messages")
    }

    /// The details name the account and where the messages are, then the
    /// subjects, each on one line; there is nothing to fix.
    func testDetails() {
        let moved: ActivityEntry = entry(.moveBack, "Inbox", foundIn: "Archive", ["Hello", "", "Two\r\n lines"])
        XCTAssertEqual(
            ActivityFormat.detailText(moved), "Work · still in Archive\nHello\n(no subject)\nTwo lines")
        XCTAssertEqual(moved.status, .error)
        XCTAssertEqual(moved.detail?.fixable, false)
        XCTAssertNil(moved.result)
        XCTAssertEqual(ActivityFormat.detailText(entry(.moveBack, "Inbox", ["Hello"])), "Work\nHello", "it is nowhere")
        XCTAssertEqual(ActivityFormat.detailText(entry(.addLabel, "Invoices", ["Hello"])), "Work\nHello")
    }

    /// A long list shows its first subjects and counts the others.
    func testALongListIsCut() {
        let five: [String] = ["1", "2", "3", "4", "5"]
        XCTAssertEqual(entry(.addLabel, "X", five).detail?.message, "1\n2\n3\n4\n5")
        XCTAssertEqual(entry(.addLabel, "X", five + ["6"]).detail?.message, "1\n2\n3\n4\n5\n+1 more")
        let many: [String] = five + Array(repeating: "6", count: 1200)
        XCTAssertEqual(entry(.addLabel, "X", many).detail?.message, "1\n2\n3\n4\n5\n+1,200 more")
    }

    /// A bug report has the counts, but no folder, label or subject.
    func testTheBugReportLeavesNamesOut() {
        let expected: [(ActivityEntry, String)] = [
            (entry(.moveBack, "Anna", foundIn: "Zebra", ["timed out"]), "Couldn't move 1 message back to a folder"),
            (entry(.removeLabel, "Anna", ["HTTP 503"]), "Couldn't remove a label from 1 message"),
            (entry(.addLabel, "Anna", ["A", "B"]), "Couldn't add a label back to 2 messages"),
        ]
        for (row, phrase) in expected {
            let line: String = ActivityReport.text(operations: [], entries: [row], accountIDs: [1], now: row.time)
            XCTAssertEqual(line.drop { $0 != " " }, " \(phrase) · Account 1")
        }
    }

    // MARK: Grouping

    /// Messages with the same source and target share a row, by the names the
    /// sidebar shows; a message counts once, and a deleted target goes by
    /// its last known name.
    func testGroups() throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archived mail", kind: .archive)
        service.addMailbox(id: 13, accountID: 1, name: "[Gmail]/Clients/Acme", kind: .folder)
        let groups: [LostUndoGroup] = ActivityEvents.lostUndoGroups(
            [
                lost(1), lost(2, foundIn: 13), lost(3), lost(1), lost(4, foundIn: nil),
                lost(1, .removeLabel, foundIn: nil, target: 13, name: "[Gmail]/Clients/Acme"),
                lost(1, .addLabel, foundIn: nil, target: 13, name: "[Gmail]/Clients/Acme"),
                lost(5, foundIn: 11, target: nil, name: "Old/One"), lost(6, foundIn: 11, target: nil, name: "Two"),
            ], mailboxes: try service.mailboxes(accountId: 1))
        XCTAssertEqual(
            groups,
            [
                LostUndoGroup(action: .moveBack, target: "Inbox", foundIn: "Archive", subjects: ["Subject 1", "Subject 3"]),
                LostUndoGroup(action: .moveBack, target: "Inbox", foundIn: "Clients/Acme", subjects: ["Subject 2"]),
                LostUndoGroup(action: .moveBack, target: "Inbox", foundIn: nil, subjects: ["Subject 4"]),
                LostUndoGroup(action: .removeLabel, target: "Clients/Acme", foundIn: nil, subjects: ["Subject 1"]),
                LostUndoGroup(action: .addLabel, target: "Clients/Acme", foundIn: nil, subjects: ["Subject 1"]),
                LostUndoGroup(action: .moveBack, target: "Old/One", foundIn: "Archive", subjects: ["Subject 5"]),
                LostUndoGroup(action: .moveBack, target: "Two", foundIn: "Archive", subjects: ["Subject 6"]),
            ])
        XCTAssertEqual(
            ActivityEvents.lostUndoGroups([lost(1)], mailboxes: []),
            [LostUndoGroup(action: .moveBack, target: "Inbox", foundIn: nil, subjects: ["Subject 1"])],
            "told also when the folders cannot be read")
    }

    // MARK: Where they are told

    /// A sync round's lost Undos are logged and shown, also when it changed nothing else.
    func testASyncRoundTells() async {
        let (service, model) = await makeApp()
        service.setSyncSummary(round([lost(1), lost(2)]), for: 1)
        await model.syncNow()
        await model.lostUndoToast?.value
        XCTAssertEqual(model.activity.entries.map(\.text), ["Couldn't move 2 messages back to Inbox"])
        XCTAssertEqual(model.activity.entries.first?.accountID, 1)
        XCTAssertEqual(model.errorToast, .undoLost("Couldn't move 2 messages back to Inbox"))
    }

    /// So are a delivery's; a second one that reads the same is another row.
    func testADeliveryTells() async {
        let (_, model) = await makeApp()
        let label: LostUndoInfo = lost(1, .removeLabel, foundIn: nil, target: 12, name: "Travel")
        for _ in 0..<2 {
            let summary: DeliverySummary = DeliverySummary(
                sent: 0, sendFailures: 0, actionsApplied: 0, actionsRejected: 1, lostUndos: [label])
            await model.delivered(1, outcome: .delivered(summary), duration: .seconds(1))
        }
        await model.lostUndoToast?.value
        XCTAssertEqual(
            model.activity.entries.map(\.text), Array(repeating: "Couldn't remove label Travel from 1 message", count: 2))
        XCTAssertEqual(model.errorToast?.message, "Couldn't remove label Travel from 1 message")
    }

    /// A round and a delivery without a lost Undo, and one with an ordinary
    /// rejected action, tell nothing.
    func testNothingIsToldWithoutALostUndo() async {
        let (_, model) = await makeApp()
        await model.delivered(
            1, outcome: .delivered(DeliverySummary(sent: 0, sendFailures: 0, actionsApplied: 0, actionsRejected: 1)),
            duration: .seconds(1))
        await model.logSync(
            SyncReport(accountID: 1, accountName: "Work", outcome: .synced(round([])), duration: .seconds(1), isLarge: false))
        XCTAssertNil(model.lostUndoToast)
        XCTAssertNil(model.errorToast)
        XCTAssertEqual(model.activity.errorCount, 0)
    }

    /// The subjects are those the lists show when it is told: the search of
    /// encrypted mail may be off since the core named them.
    func testTheSubjectIsTheOneShownByThen() async {
        let (service, model) = await makeApp()
        service.updateMessage(1) { $0.subject = "..." }
        await model.tellLostUndos([lost(1), lost(2), lost(99)], accountID: 1, accountName: "Work")
        XCTAssertEqual(model.activity.entries.first?.detail?.message, "...\nSubject 2\nSubject 99", "99 is gone")

        service.messageRowError = RimuError.Storage(message: "disk")
        await model.tellLostUndos([lost(1)], accountID: 1, accountName: "Work")
        XCTAssertEqual(model.activity.entries.first?.detail?.message, "(no subject)")
    }

    /// The subject of a message that is gone may be from inside an encrypted
    /// one: it is not told once the search was turned off, nor when that
    /// happens while the subjects are read, nor after the search is on again.
    func testTheSubjectOfAMessageThatIsGoneIsNotToldOnceTheSearchWasOff() async throws {
        for isOffBefore in [true, false] {
            let (service, model) = await makeApp()
            model.setSearchEncryptedMail(true)
            await model.encryption.searchChoiceWriter?.value
            await model.tellLostUndos([lost(99)], accountID: 1, accountName: "Work")
            XCTAssertEqual(model.activity.entries.first?.detail?.message, "Subject 99")
            let hold: HeldCall = HeldCall()
            if isOffBefore {
                model.setSearchEncryptedMail(false)
                await model.encryption.searchChoiceWriter?.value
                model.setSearchEncryptedMail(true)
                await model.encryption.searchChoiceWriter?.value
                hold.release()
            }
            service.beforeMessageRowHook = { hold.wait() }
            let telling: Task<Void, Never> = Task { await model.tellLostUndos([lost(99)], accountID: 1, accountName: "Work") }
            if !isOffBefore {
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                model.setSearchEncryptedMail(false)
                await model.encryption.searchChoiceWriter?.value
                hold.release()
            }
            await telling.value
            XCTAssertEqual(model.activity.entries.count, 2)
            XCTAssertEqual(model.activity.entries.first?.detail?.message, "(no subject)", "off before: \(isOffBefore)")
        }
    }

    /// Turning the search of encrypted mail off takes the subjects out of the
    /// log, in the window and on disk, also of rows from an earlier launch.
    /// Turning it on leaves them, and other errors keep their details.
    func testTurningTheSearchOffForgetsTheSubjects() async {
        let now: Date = Date()
        let error: ActivityEntry = ActivityEntry(
            time: now, accountID: 1, accountName: "Work", status: .error, text: "Sign-in failed", result: nil,
            detail: ActivityErrorDetail(host: "imap.example.com", message: "invalid_grant", fixable: true))
        let earlier: ActivityEntry = ActivityEvents.lostUndo(
            accountID: 1, accountName: "Work",
            group: LostUndoGroup(action: .addLabel, target: "Travel", foundIn: nil, subjects: ["Offer"]),
            now: now.addingTimeInterval(-3600))
        let storage: MemoryActivityLogStorage = MemoryActivityLogStorage(entries: [earlier, error])
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archived mail", kind: .archive)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            activityStorage: storage)
        await model.tellLostUndos([lost(1)], accountID: 1, accountName: "Work")

        model.setSearchEncryptedMail(true)
        await model.encryption.searchChoiceWriter?.value
        XCTAssertEqual(model.activity.entries.first?.detail?.message, "Subject 1")

        model.setSearchEncryptedMail(false)
        await model.encryption.searchChoiceWriter?.value
        XCTAssertEqual(model.activity.entries.map(\.detail?.message), ["", "invalid_grant", ""])
        XCTAssertEqual(model.activity.entries.map(\.text).first, "Couldn't move 1 message back to Inbox")
        XCTAssertEqual(model.activity.entries.first.map(ActivityFormat.detailText), "Work · still in Archive")
        XCTAssertEqual(storage.stored, model.activity.entries.reversed())
    }

    // MARK: The toast

    /// "Details" opens the Activity window under Errors with the row's
    /// details open, and takes the toast away. A filter for another account goes.
    func testDetailsOpensTheRow() async throws {
        let (_, model) = await makeApp()
        XCTAssertEqual(ErrorToast.undoLost("X").action, "Details")
        XCTAssertFalse(ErrorToast.undoLost("X").showsInSettings)
        for (filter, expected) in [(Int64(2), Int64?.none), (1, 1)] {
            await model.tellLostUndos([lost(1)], accountID: 1, accountName: "Work")
            await model.lostUndoToast?.value
            let row: ActivityEntry = try XCTUnwrap(model.activity.entries.first)
            model.activity.filter = .running
            model.activity.accountFilter = filter
            let requests: Int = model.activityWindowRequest

            await model.startRetryingError().value

            XCTAssertNil(model.errorToast)
            XCTAssertEqual(model.activityWindowRequest, requests + 1)
            XCTAssertEqual(model.activity.filter, .errors)
            XCTAssertEqual(model.activity.accountFilter, expected)
            XCTAssertTrue(model.activity.expanded.contains(row.id))
            XCTAssertEqual(model.activity.sections().first?.entries.first?.id, row.id)
        }
    }

    /// The toast comes by itself, so it does not take away an undo bar: it
    /// follows when that is gone. The row is there at once.
    func testTheToastWaitsForTheUndoBar() async {
        let sleeper: ManualSleeper = ManualSleeper()
        let (_, model) = await makeApp(sleep: { try await sleeper.sleep($0) })
        await model.open(1)
        await model.perform(.archive)
        XCTAssertNotNil(model.undo.offer)

        await model.tellLostUndos([lost(1)], accountID: 1, accountName: "Work")
        XCTAssertEqual(model.activity.entries.first?.text, "Couldn't move 1 message back to Inbox")
        for _ in 0..<20 {
            await Task.yield()
        }
        XCTAssertNotNil(model.undo.offer)
        XCTAssertNil(model.errorToast)

        while model.undo.offer != nil {
            sleeper.advance()
            await Task.yield()
        }
        await model.lostUndoToast?.value
        XCTAssertEqual(model.errorToast, .undoLost("Couldn't move 1 message back to Inbox"))
    }

    // MARK: Pictures

    /// The sample for pictures has the drawn rows and their toast.
    func testTheSnapshotSample() async {
        let (_, model) = await makeApp()
        XCTAssertEqual(DevSnapshot.activitySample(environment: ["RIMU_SNAPSHOT_ACTIVITY_SAMPLE": "undo-failed"]), .undoFailed)
        ActivitySnapshotSample.apply(.undoFailed, to: model)
        XCTAssertEqual(
            model.activity.entries.map(\.text),
            [
                "Couldn't move 1 message back to Inbox", "Couldn't remove label Travel from 1 message",
                "Couldn't add label Invoices back to 2 messages",
            ])
        XCTAssertEqual(model.activity.filter, .errors)
        XCTAssertEqual(model.activity.expanded, [model.activity.entries[0].id])
        XCTAssertEqual(
            ActivityFormat.detailText(model.activity.entries[0]),
            "Rimu OSS · still in Archive\n[rimu] PR #42: IMAP IDLE reconnect with backoff")
        XCTAssertEqual(model.errorToast, .undoLost("Couldn't move 1 message back to Inbox"))
    }
}
