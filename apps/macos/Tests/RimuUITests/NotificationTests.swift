import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Dock badge and new-mail notifications over fakes (no dock, no notification
/// center, preferences in memory).
@MainActor
final class NotificationTests: XCTestCase {
    /// Records badge labels.
    final class FakeDock: DockBadge {
        /// Every label set, in order.
        private(set) var labels: [String?] = []

        /// Record the label.
        ///
        /// - Parameter label: The label.
        func setBadge(_ label: String?) {
            labels.append(label)
        }
    }

    /// Records notifications and permission requests; answers clicks on demand.
    final class FakePoster: NotificationPoster {
        /// What `requestAuthorization` answers.
        var grants: Bool = true
        /// What happens while permission is asked.
        var whileAsked: @MainActor () -> Void = {}
        /// What happens once a notification was posted.
        var afterPost: @MainActor () -> Void = {}
        /// How often permission was asked.
        private(set) var requests: Int = 0
        /// Posted notifications, in order.
        private(set) var posted: [MailNotification] = []
        /// The response handler.
        private(set) var handler: (@MainActor (NotificationAction, NotificationTarget?) -> Void)?

        /// Record a request.
        ///
        /// - Returns: `grants`.
        func requestAuthorization() async -> Bool {
            requests += 1
            whileAsked()
            return grants
        }

        /// Record a notification.
        ///
        /// - Parameter notification: The notification.
        func post(_ notification: MailNotification) async {
            posted.append(notification)
            afterPost()
        }

        /// Keep the handler.
        ///
        /// - Parameter handler: The handler.
        func setResponseHandler(_ handler: @escaping @MainActor (NotificationAction, NotificationTarget?) -> Void) {
            self.handler = handler
        }
    }

    /// The fakes of one app run.
    struct Rig {
        /// The core.
        let service: FakeMailService
        /// The dock.
        let dock: FakeDock
        /// The notification center.
        let poster: FakePoster
        /// The preferences (survive a "restart").
        let preferences: MemoryPreferences
        /// The model.
        let model: AppModel
    }

    /// The tests' clock: just after the fake's messages are dated
    /// (message `n` is dated `1_700_000_000 - n`), so they count as recent.
    static let now: Date = Date(timeIntervalSince1970: 1_700_000_000)

    /// Whether the fake app is frontmost.
    private var active: Bool = false
    /// How often the app was activated.
    private var activations: Int = 0

    /// One account (me@example.com, inbox 10 with 1...3, 3 read) and a model.
    ///
    /// - Parameters:
    ///   - service: Reuse a core (for a restart).
    ///   - preferences: Reuse preferences (for a restart).
    /// - Returns: The rig.
    private func makeRig(service: FakeMailService? = nil, preferences: MemoryPreferences = MemoryPreferences()) async -> Rig {
        let core: FakeMailService = service ?? {
            let fake: FakeMailService = FakeMailService()
            fake.addAccount(id: 1, email: "me@example.com", displayName: "Work")
            fake.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            fake.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
            fake.addMessages([3, 2], to: 10)
            fake.addMessages([1], to: 10, read: true)
            return fake
        }()
        let dock: FakeDock = FakeDock()
        let poster: FakePoster = FakePoster()
        let environment: AppEnvironment = AppEnvironment(
            preferences: preferences,
            dock: dock,
            notifications: poster,
            isAppActive: { [unowned self] in self.active },
            activateApp: { [unowned self] in self.activations += 1 },
            now: { Self.now }
        )
        let model: AppModel = AppModel(
            service: core,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            environment: environment
        )
        await model.loadInitialState()
        // As after the first sync: everything stored so far counts as seen.
        await model.notifier.markAllSeen(accountID: 1)
        return Rig(service: core, dock: dock, poster: poster, preferences: preferences, model: model)
    }

    // MARK: Badge

    /// The badge follows All inboxes' unread count across refreshes, actions and events.
    func testBadgeNumbers() async {
        let rig: Rig = await makeRig()
        XCTAssertEqual(rig.dock.labels.last, "2")

        await rig.model.open(3)
        XCTAssertEqual(rig.dock.labels.last, "1", "opening marks read")

        rig.service.receive([20, 21], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 2))
        XCTAssertEqual(rig.dock.labels.last, "3")

        await rig.model.open(20)
        await rig.model.perform(.archive)
        XCTAssertEqual(rig.dock.labels.last, "1")

        rig.model.notificationSettings.showsDockBadge = false
        rig.model.refreshBadge()
        XCTAssertEqual(rig.dock.labels.last, .some(nil), "off hides the badge")
        XCTAssertEqual(BadgeController.label(for: 0), nil)
        XCTAssertEqual(BadgeController.label(for: 1000), "999+")
    }

    /// Unchanged counts do not touch the dock again.
    func testBadgeSkipsRepeats() async {
        let rig: Rig = await makeRig()
        let count: Int = rig.dock.labels.count
        await rig.model.sidebar.load()
        XCTAssertEqual(rig.dock.labels.count, count)
    }

    // MARK: Which messages

    /// New unread mail is notified once with sender, subject, preview and thread;
    /// permission is asked once, only when there is something to show.
    func testNewUnreadMailIsNotifiedOnce() async {
        let rig: Rig = await makeRig()
        XCTAssertEqual(rig.poster.requests, 0, "not asked at launch")

        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))

        XCTAssertEqual(rig.poster.requests, 1)
        XCTAssertEqual(rig.poster.posted.count, 1)
        let note: MailNotification = rig.poster.posted[0]
        XCTAssertEqual(note.title, "Sender 20")
        XCTAssertEqual(note.subtitle, "Subject 20")
        XCTAssertEqual(note.body, "Preview 20")
        XCTAssertEqual(note.threadIdentifier, "thread-20")
        XCTAssertEqual(note.target, NotificationTarget(messageID: 20, threadID: 20, mailboxID: 10, accountID: 1))

        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.count, 1, "not twice")
        rig.service.receive([21], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-20", "message-21"])
        XCTAssertEqual(rig.poster.requests, 2, "the system is asked each time something is about to be posted")
    }

    /// Own mail and read mail are not notified; events without new mail ask nothing.
    func testOwnAndReadMailAreSkipped() async {
        let rig: Rig = await makeRig()
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 0))
        XCTAssertEqual(rig.poster.requests, 0)

        rig.service.receive([20], in: 10, from: "ME@example.com")
        rig.service.receive([21], in: 10, read: true)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 2))
        XCTAssertTrue(rig.poster.posted.isEmpty)
        XCTAssertEqual(rig.poster.requests, 0, "nothing to show, nothing asked")
    }

    /// After a restart (same preferences) nothing already notified comes back.
    func testNotNotifiedAgainAfterRestart() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        let first: Rig = await makeRig(preferences: preferences)
        first.service.receive([20], in: 10)
        await first.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(first.poster.posted.count, 1)

        let second: Rig = await makeRig(service: first.service, preferences: preferences)
        await second.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(second.poster.posted.isEmpty)
    }

    /// More than three new messages: three notifications and a summary.
    func testCapAndSummary() async {
        let rig: Rig = await makeRig()
        rig.service.receive([24, 23, 22, 21, 20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 5))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-24", "message-23", "message-22", "summary-1-24"])
        XCTAssertEqual(rig.poster.posted.last?.title, "5 new messages in Work")
        XCTAssertNil(rig.poster.posted.last?.target)
    }

    /// An account turned off gets none; previews off say only who wrote.
    func testPerAccountOffAndPreviewOff() async {
        let rig: Rig = await makeRig()
        rig.model.notificationSettings.setNotifies(false, for: 1)
        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(rig.poster.posted.isEmpty)

        rig.model.notificationSettings.setNotifies(true, for: 1)
        rig.model.notificationSettings.showsPreview = false
        rig.service.receive([21], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-21"], "the muted message stays unnotified")
        XCTAssertEqual(rig.poster.posted.first?.title, "New message from Sender 21")
        XCTAssertEqual(rig.poster.posted.first?.subtitle, "")
        XCTAssertEqual(rig.poster.posted.first?.body, "")
    }

    /// No notification for the conversation open in the frontmost app; others still come.
    func testSuppressedWhileThatConversationIsOpen() async {
        let rig: Rig = await makeRig()
        rig.service.receive([20], in: 10)
        rig.service.setThread([20, 3], threadId: 3)
        await rig.model.open(3)
        active = true

        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(rig.poster.posted.isEmpty)
        let opened: [UInt64] = rig.model.reader.state.messages.filter(\.isExpanded).map(\.id)

        active = false
        rig.service.receive([21], in: 10)
        rig.service.setThread([21, 3], threadId: 3)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-21"], "not suppressed when the app is in the background")
        XCTAssertTrue(rig.model.reader.state.messages.contains { $0.id == 21 }, "the open conversation has it")
        XCTAssertEqual(rig.model.reader.state.messages.filter(\.isExpanded).map(\.id), opened, "it stays collapsed")
        XCTAssertEqual(rig.model.reader.state.messages.first { $0.id == 21 }?.message.isRead, false, "nobody read it")

        active = true
        rig.service.receive([22], in: 10)
        rig.service.setThread([22, 3], threadId: 3)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-21"], "on screen in the app in front")
        XCTAssertEqual(rig.model.reader.state.messages.first { $0.id == 22 }?.isExpanded, true)
        XCTAssertEqual(rig.model.reader.state.messages.first { $0.id == 22 }?.message.isRead, true)
    }

    /// The user turns to another app or tab while the refresh that brings a
    /// message reads the conversation, or its body: the message stays
    /// collapsed and unread, and is notified for.
    func testAMessageArrivingAsTheUserLooksAwayIsNotRead() async throws {
        for leaving in ["app", "tab", "stays"] {
            for held in ["conversation", "body"] {
                let name: String = "\(leaving), \(held)"
                let rig: Rig = await makeRig()
                await rig.model.open(3)
                active = true
                rig.service.receive([20], in: 10)
                rig.service.setThread([20, 3], threadId: 3)
                let call: HeldCall = HeldCall()
                if held == "conversation" {
                    rig.service.threadOutgoingHook = { call.wait() }
                } else {
                    rig.service.renderHook = { id in
                        if id == 20 {
                            call.wait()
                        }
                    }
                }
                let arriving: Task<Void, Never> = Task { @MainActor in
                    await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
                }
                try await QuickReplyFixtures.waitUntil { call.isWaiting }
                rig.service.threadOutgoingHook = nil
                switch leaving {
                case "app": active = false
                case "tab": await rig.model.openInNewTab(1)
                default: break
                }
                call.release()
                await arriving.value

                let stays: Bool = leaving == "stays"
                let arrived: ThreadMessage = try XCTUnwrap(rig.model.reader.state.messages.first { $0.id == 20 }, name)
                XCTAssertEqual(arrived.isExpanded, stays, name)
                XCTAssertEqual(arrived.message.isRead, stays, name)
                XCTAssertEqual(rig.service.message(20)?.isRead, stays, name)
                XCTAssertEqual(rig.poster.posted.map(\.identifier), stays ? [] : ["message-20"], name)
            }
        }
    }

    /// What may change about message 20 while its notification waits.
    private enum Change: CaseIterable {
        /// Nothing.
        case nothing
        /// The search of encrypted mail was turned off: the row says only the outside.
        case relisted
        /// The message was deleted.
        case gone
        /// The message cannot be read.
        case unreadable
        /// Previews were turned off.
        case previewsOff
        /// The account was turned off.
        case accountOff
    }

    /// A notification of new mail, and of a conversation back from Snoozed,
    /// says what may be shown when it is posted, whatever it waited for: the
    /// system's answer or the notification before it.
    func testWhatANotificationSaysIsReadWhenItIsPosted() async throws {
        for isReturned in [false, true] {
            for waitsForAnother in [false, true] {
                for change in Change.allCases {
                    let name: String = "returned: \(isReturned), after another: \(waitsForAnother), \(change)"
                    let ids: [UInt64] = waitsForAnother ? [21, 20] : [20]
                    let rig: Rig = await makeRig()
                    rig.service.receive(ids, in: 10)
                    rig.service.updateMessage(20) { ($0.subject, $0.preview) = ("Offer for the studio", "Private offer text") }
                    let apply: @MainActor () -> Void = {
                        switch change {
                        case .nothing: break
                        case .relisted:
                            rig.service.updateMessage(20) { ($0.subject, $0.preview) = ("...", "Encrypted message") }
                        case .gone: rig.service.purgeMessage(20)
                        case .unreadable: rig.service.messageRowError = RimuError.Storage(message: "disk")
                        case .previewsOff: rig.model.notificationSettings.showsPreview = false
                        case .accountOff: rig.model.notificationSettings.setNotifies(false, for: 1)
                        }
                    }
                    if waitsForAnother {
                        rig.poster.afterPost = apply
                    } else {
                        rig.poster.whileAsked = apply
                    }
                    if isReturned {
                        let rows: [MessageRow] = ids.compactMap { id in
                            var row: MessageRow? = rig.service.message(id)
                            row?.mailboxId = 10
                            return row
                        }
                        let account: AccountInfo = try XCTUnwrap(rig.model.sidebar.accounts.first)
                        await rig.model.notifier.returned(rows) { _ in (account, 10) }
                    } else {
                        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
                    }

                    let notes: [MailNotification] = rig.poster.posted.filter { $0.identifier == "message-20" }
                    let texts: [[String]] = notes.map { [$0.title, $0.subtitle, $0.body] }
                    switch change {
                    case .nothing: XCTAssertEqual(texts, [["Sender 20", "Offer for the studio", "Private offer text"]], name)
                    case .relisted: XCTAssertEqual(texts, [["Sender 20", "...", "Encrypted message"]], name)
                    case .gone, .accountOff: XCTAssertEqual(texts, [], name)
                    case .unreadable, .previewsOff: XCTAssertEqual(texts, [["New message from Sender 20", "", ""]], name)
                    }
                    XCTAssertEqual(
                        notes.compactMap(\.target),
                        notes.map { _ in NotificationTarget(messageID: 20, threadID: 20, mailboxID: 10, accountID: 1) }, name)
                    XCTAssertEqual(rig.poster.posted.count, notes.count + (waitsForAnother ? 1 : 0), name)
                }
            }
        }
    }

    /// While permission is refused nothing is posted and the badge still
    /// updates; a refusal is not final for the run: once the user allows
    /// notifications (the prompt can go unanswered at launch), the next new
    /// mail is notified.
    func testDeniedQuietlyThenAllowedLater() async {
        let rig: Rig = await makeRig()
        rig.poster.grants = false
        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        rig.service.receive([21], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(rig.poster.posted.isEmpty)
        XCTAssertEqual(rig.model.notifier.authorization, .denied)
        XCTAssertEqual(rig.dock.labels.last, "4")
        let markWhileDenied: UInt64? = rig.model.notificationSettings.lastNotified(1)

        rig.poster.grants = true
        rig.service.receive([22], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-22"], "allowed later in the same run")
        XCTAssertEqual(rig.model.notifier.authorization, .granted)
        XCTAssertNotEqual(rig.model.notificationSettings.lastNotified(1), markWhileDenied)
    }

    /// A large import that stores older mail later (higher ids, older dates)
    /// never notifies: after the sync the mark is the latest stored id.
    func testImportOfOlderMailDoesNotNotify() async {
        let rig: Rig = await makeRig()
        rig.service.scriptSync(
            [
                FakeMailService.SyncStep(mailbox: "INBOX", done: 300, total: 600, newMessages: [60]),
                FakeMailService.SyncStep(mailbox: "INBOX", done: 600, total: 600, newMessages: [61, 62]),
            ],
            for: 1
        )
        rig.service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 3, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 1)
        rig.model.notificationSettings.setNotifies(true, for: 1)
        await rig.model.installObserver()
        await rig.model.syncNow()
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(rig.poster.posted.isEmpty)
        XCTAssertEqual(rig.model.notificationSettings.lastNotified(1), 62)
    }

    /// Mail stored after the mark notifies even when its date is old.
    func testLaterStoredMailWithAnOldDateNotifies() async {
        let rig: Rig = await makeRig()
        rig.service.receive([90], in: 10)
        XCTAssertLessThan(rig.service.message(90)?.date ?? 0, rig.service.message(2)?.date ?? 0, "dated before older mail")
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-90"])
        XCTAssertEqual(rig.model.notificationSettings.lastNotified(1), 90)
    }

    /// The mark only moves forward.
    func testMarkOnlyMovesForward() async {
        let rig: Rig = await makeRig()
        rig.model.notificationSettings.setLastNotified(500, for: 1)
        await rig.model.notifier.markAllSeen(accountID: 1)
        XCTAssertEqual(rig.model.notificationSettings.lastNotified(1), 500)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.model.notificationSettings.lastNotified(1), 500)
    }

    /// An account without a mark gets one at its first event and is not flooded.
    func testFirstEventWithoutMarkSetsIt() async {
        let rig: Rig = await makeRig()
        rig.preferences.set(nil, forKey: "notifications.lastNotified.1")
        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertTrue(rig.poster.posted.isEmpty)
        XCTAssertEqual(rig.model.notificationSettings.lastNotified(1), 20)
    }

    // MARK: Launch, sync rounds and old mail

    /// Permission is asked at launch when an account exists, and not without one.
    func testPermissionAskedAtLaunch() async {
        let rig: Rig = await makeRig()
        await rig.model.start()
        rig.model.sync.stopSchedule()
        XCTAssertEqual(rig.poster.requests, 1)
        XCTAssertEqual(rig.model.notifier.authorization, .granted)
        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        XCTAssertEqual(rig.poster.requests, 2, "asked again when something is about to be posted")

        let empty: Rig = await makeRig(service: FakeMailService())
        await empty.model.start()
        empty.model.sync.stopSchedule()
        XCTAssertEqual(empty.poster.requests, 0)
    }

    /// Permission is not asked at launch when every account is turned off.
    func testPermissionNotAskedWhenAllAccountsAreOff() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        let rig: Rig = await makeRig(preferences: preferences)
        rig.model.notificationSettings.setNotifies(false, for: 1)
        await rig.model.start()
        rig.model.sync.stopSchedule()
        XCTAssertEqual(rig.poster.requests, 0)
    }

    /// Live updates start at launch without waiting for a successful sync.
    func testPushStartsBeforeSync() async {
        let rig: Rig = await makeRig()
        rig.service.failSync(with: RimuError.Network(message: "slow"), for: 1)
        await rig.model.start()
        rig.model.sync.stopSchedule()
        XCTAssertTrue(rig.model.sync.succeededAccounts.isEmpty)
        XCTAssertEqual(rig.model.push.running, [1])
        XCTAssertEqual(rig.service.calls.filter { $0 == "startPush" }.count, 1)
    }

    /// A sync round that brought new mail notifies it.
    func testSyncRoundNotifies() async {
        let rig: Rig = await makeRig()
        rig.service.receive([20, 21], in: 10)
        rig.service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 2, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 1)
        await rig.model.syncNow()
        XCTAssertEqual(Set(rig.poster.posted.map(\.identifier)), ["message-20", "message-21"])
    }

    /// Mail reported by both the live connection and a sync round notifies once.
    func testLiveAndSyncNotifyOnce() async {
        let rig: Rig = await makeRig()
        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        rig.service.setSyncSummary(
            SyncSummary(sent: 0, sendFailures: 0, newMessages: 1, actionsApplied: 0, actionsRejected: 0, indexed: 0), for: 1)
        await rig.model.syncNow()
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-20"])
    }

    /// Mail dated more than 24 hours ago is not notified (a long download
    /// storing old mail after the mark); recent mail in the same batch is,
    /// and the mark moves over both.
    func testOldMailIsSkipped() async {
        let rig: Rig = await makeRig()
        // Message n is dated 1_700_000_000 - n: 100,000 is about 28 hours old.
        rig.service.receive([100_000, 21], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 2))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-21"])
        XCTAssertEqual(rig.model.notificationSettings.lastNotified(1), 100_000)
    }

    /// A brand-new account whose inbox the sidebar does not list yet: the
    /// sidebar is read again once, then the mail notifies.
    func testInboxNotListedYet() async {
        let rig: Rig = await makeRig()
        rig.service.addAccount(id: 2, email: "new@example.com", displayName: "New")
        rig.service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        rig.model.notificationSettings.setLastNotified(3, for: 2)
        rig.service.receive([30], in: 20)
        await rig.model.handle(.mailChanged(accountId: 2, newMessages: 1))
        XCTAssertEqual(rig.poster.posted.map(\.identifier), ["message-30"])
    }

    // MARK: Clicks and actions

    /// A click activates the app, shows All inboxes and opens the conversation.
    func testClickOpensTheConversation() async throws {
        let rig: Rig = await makeRig()
        await rig.model.select(.smart(.trash))
        rig.service.receive([20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 1))
        let target: NotificationTarget = try XCTUnwrap(rig.poster.posted.first?.target)

        await rig.model.handleNotification(.open, target: target)

        XCTAssertEqual(activations, 1)
        XCTAssertEqual(rig.model.sidebar.selection, .smart(.allInboxes))
        XCTAssertEqual(rig.model.list.selectedID, 20)
        XCTAssertEqual(rig.model.reader.state.row?.id, 20)
    }

    /// Archive and Mark as Read act on the conversation without opening anything.
    func testArchiveAndMarkReadActions() async throws {
        let rig: Rig = await makeRig()
        rig.service.receive([21, 20], in: 10)
        await rig.model.handle(.mailChanged(accountId: 1, newMessages: 2))
        let targets: [NotificationTarget] = rig.poster.posted.compactMap(\.target)
        XCTAssertEqual(targets.map(\.messageID), [21, 20])

        await rig.model.handleNotification(.archive, target: targets[0])
        XCTAssertEqual(rig.service.calls.filter { $0 == "archiveThread" }.count, 1)
        XCTAssertFalse(rig.service.ids(in: 10).contains(21))

        await rig.model.handleNotification(.markRead, target: targets[1])
        XCTAssertEqual(rig.service.message(20)?.isRead, true)
        XCTAssertEqual(activations, 0, "actions do not bring the app forward")
        XCTAssertNil(rig.model.reader.state.row)
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// The poster's response handler is wired to the model.
    func testResponseHandlerIsInstalled() async {
        let rig: Rig = await makeRig()
        XCTAssertNotNil(rig.poster.handler)
    }

    // MARK: No bundle

    /// Without a bundle identifier no notification center is created.
    func testNoBundleUsesNoNotifications() async throws {
        let bare: Bundle = try XCTUnwrap(Bundle(path: FileManager.default.temporaryDirectory.path))
        XCTAssertNil(bare.bundleIdentifier)
        let poster: NotificationPoster = NotificationPosterFactory.make(bundle: bare)
        XCTAssertTrue(poster is NoNotifications)
        let allowed: Bool = await poster.requestAuthorization()
        XCTAssertFalse(allowed)
    }
}
