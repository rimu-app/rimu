import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Settings › General: the preferences, the pop-up menus, the account for
/// new mail and the undo-send delay through a send.
@MainActor
final class GeneralSettingsTests: XCTestCase {
    /// A model with two accounts and a delivery timer the test drives.
    ///
    /// - Parameters:
    ///   - sleeper: Stands in for the delivery timers.
    ///   - preferences: Where the preferences live.
    ///   - accounts: How many accounts to add (1 or 2).
    /// - Returns: The fake and the model, loaded.
    private func makeApp(
        _ sleeper: ManualSleeper = ManualSleeper(), preferences: MemoryPreferences = MemoryPreferences(), accounts: Int = 2
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        if accounts > 1 {
            service.addAccount(id: 2, email: "two@example.com", displayName: "Personal")
            service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        }
        let environment: AppEnvironment = AppEnvironment(
            preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
            isAppActive: { false }, activateApp: {})
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(60),
            environment: environment,
            deliverySleep: { try await sleeper.sleep($0) }
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// Queue a message through compose.
    ///
    /// - Parameter model: The model.
    /// - Returns: The sent draft's model.
    @discardableResult
    private func sendOne(_ model: AppModel) async throws -> ComposeModel {
        model.composeNew()
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first { $0.phase == .editing })
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Hi")
        _ = await draft.send()
        return draft
    }

    /// Wait until the sleeper has a pending sleep.
    ///
    /// - Parameter sleeper: The sleeper.
    private func waitForSleep(_ sleeper: ManualSleeper) async {
        for _ in 0..<200 where sleeper.pending.isEmpty {
            await Task.yield()
        }
    }

    // MARK: Preferences

    /// Defaults: no chosen account, 5 seconds; both are remembered; a stored
    /// delay that is not on offer counts as unset.
    func testDefaultsAndPersistence() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let settings: GeneralSettings = GeneralSettings(store: preferences)
        XCTAssertNil(settings.newMailAccountID)
        XCTAssertEqual(settings.undoSendSeconds, 5)
        XCTAssertEqual(GeneralSettings.undoSendChoices, [0, 5, 10, 20, 30])

        settings.newMailAccountID = 7
        settings.undoSendSeconds = 20
        let again: GeneralSettings = GeneralSettings(store: preferences)
        XCTAssertEqual(again.newMailAccountID, 7)
        XCTAssertEqual(again.undoSendSeconds, 20)

        again.newMailAccountID = nil
        XCTAssertNil(GeneralSettings(store: preferences).newMailAccountID)
        preferences.set(7, forKey: "general.undoSendSeconds")
        XCTAssertEqual(GeneralSettings(store: preferences).undoSendSeconds, 5)
    }

    /// Replies start in the quick reply; the choice is remembered, and a
    /// stored one that is not on offer counts as the default.
    func testReplyEditor() {
        let preferences: MemoryPreferences = MemoryPreferences()
        XCTAssertEqual(GeneralSettings(store: preferences).replyEditor, .quickReply)
        for editor in ReplyEditor.allCases {
            GeneralSettings(store: preferences).replyEditor = editor
            XCTAssertEqual(GeneralSettings(store: preferences).replyEditor, editor)
        }
        preferences.set("side", forKey: "general.replyEditor")
        XCTAssertEqual(GeneralSettings(store: preferences).replyEditor, .quickReply)
        preferences.set(1, forKey: "general.replyEditor")
        XCTAssertEqual(GeneralSettings(store: preferences).replyEditor, .quickReply)
    }

    /// The menu of "Reply and forward in": the three editors, the current one checked.
    func testReplyEditorMenu() async {
        let (_, model) = await makeApp()
        for (index, editor) in ReplyEditor.allCases.enumerated() {
            model.toggleGeneralMenu(.replyEditor)
            model.chooseGeneralMenuRow(index)
            XCTAssertNil(model.settings.generalMenu)
            XCTAssertEqual(model.general.replyEditor, editor)
            XCTAssertEqual(
                model.generalMenuRows(.replyEditor),
                ["Quick reply", "Full editor", "Full editor in Zen"].map {
                    GeneralMenuRow(title: $0, dotIndex: nil, isCurrent: $0 == editor.title)
                })
        }
    }

    /// "Off" and "N seconds".
    func testUndoSendTitles() {
        XCTAssertEqual(GeneralSettings.undoSendChoices.map(GeneralSettings.undoSendTitle), ["Off", "5 seconds", "10 seconds", "20 seconds", "30 seconds"])
    }

    // MARK: New mail from

    /// The first account until one is chosen; the choice decides new mail in
    /// a view that spans accounts, the account in view still wins in its own
    /// mailbox; a removed choice falls back to the first remaining account.
    func testNewMailAccount() async throws {
        let (_, model) = await makeApp()
        XCTAssertTrue(model.showsNewMailAccountRow)
        XCTAssertEqual(model.newMailAccount?.id, 1)

        model.toggleGeneralMenu(.newMailAccount)
        XCTAssertEqual(
            model.generalMenuRows(.newMailAccount),
            [
                GeneralMenuRow(title: "Work", dotIndex: 0, isCurrent: true),
                GeneralMenuRow(title: "Personal", dotIndex: 1, isCurrent: false),
            ])
        model.chooseGeneralMenuRow(1)
        XCTAssertNil(model.settings.generalMenu, "a choice closes the menu")
        XCTAssertEqual(model.general.newMailAccountID, 2)
        XCTAssertEqual(model.newMailAccount?.id, 2)

        model.composeNew()
        XCTAssertEqual(model.compose.models.values.first?.draft.accountID, 2, "All inboxes: the chosen account")
        model.compose.remove(try XCTUnwrap(model.compose.models.keys.first))
        await model.selectMailbox(10)
        model.composeNew()
        XCTAssertEqual(model.compose.models.values.first?.draft.accountID, 1, "in an account's mailbox: that account")

        try await model.removeAccount(2)
        XCTAssertNil(model.general.newMailAccountID)
        XCTAssertEqual(model.newMailAccount?.id, 1)
        XCTAssertFalse(model.showsNewMailAccountRow, "one account: nothing to choose")
    }

    /// With one account the row is hidden.
    func testRowIsHiddenWithOneAccount() async {
        let (_, model) = await makeApp(accounts: 1)
        XCTAssertFalse(model.showsNewMailAccountRow)
        XCTAssertEqual(model.newMailAccount?.id, 1)
    }

    // MARK: Menus

    /// A menu opens on its current value, the arrows stop at the ends,
    /// Return chooses, a click on the open menu's button and leaving the
    /// pane close it.
    func testUndoSendMenu() async {
        let (_, model) = await makeApp()
        model.toggleGeneralMenu(.undoSend)
        XCTAssertEqual(model.settings.generalMenu, GeneralMenuState(menu: .undoSend, highlighted: 1), "5 seconds")
        XCTAssertEqual(model.generalMenuRows(.undoSend).map(\.title), ["Off", "5 seconds", "10 seconds", "20 seconds", "30 seconds"])
        XCTAssertEqual(model.generalMenuRows(.undoSend).map(\.isCurrent), [false, true, false, false, false])

        model.moveGeneralMenuHighlight(by: -1)
        model.moveGeneralMenuHighlight(by: -1)
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 0)
        for _ in 0..<9 {
            model.moveGeneralMenuHighlight(by: 1)
        }
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 4)
        model.settings.highlightGeneralMenuRow(3)
        model.chooseHighlightedGeneralMenuRow()
        XCTAssertEqual(model.general.undoSendSeconds, 20)
        XCTAssertNil(model.settings.generalMenu)

        model.toggleGeneralMenu(.undoSend)
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 3)
        model.toggleGeneralMenu(.newMailAccount)
        XCTAssertEqual(model.settings.generalMenu?.menu, .newMailAccount, "one menu at a time")
        model.toggleGeneralMenu(.newMailAccount)
        XCTAssertNil(model.settings.generalMenu)

        model.toggleGeneralMenu(.undoSend)
        model.settings.select(.appearance)
        XCTAssertNil(model.settings.generalMenu)
    }

    // MARK: Undo send

    /// The delivery wait is the delay plus a margin, and nothing when off.
    func testDeliveryWaits() {
        XCTAssertEqual(DeliveryCoordinator.sendDelay(undoSeconds: 0), .zero)
        XCTAssertEqual(DeliveryCoordinator.sendDelay(undoSeconds: 20), .milliseconds(20500))
        XCTAssertEqual(DeliveryCoordinator.sendDelay, .milliseconds(5500))
    }

    /// A send is queued with the chosen delay: the undo offer and the
    /// delivery timer last as long, and `z` can take it back that long.
    func testChosenDelayAppliesToTheSend() async throws {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        model.general.undoSendSeconds = 20
        let draft: ComposeModel = try await sendOne(model)
        await waitForSleep(sleeper)

        XCTAssertEqual(service.sentUndoSeconds, [20])
        XCTAssertEqual(draft.sentUndoSeconds, 20)
        XCTAssertEqual(sleeper.pending, [.milliseconds(20500)])
        XCTAssertEqual(model.undo.offer?.isSend, true)
        XCTAssertEqual(model.undo.history.entries.first?.sendWindow, 20)
        XCTAssertEqual(model.sendFollowUpDelay(undoSeconds: 20), .seconds(75), "the follow-up shifts with the delay")
    }

    /// Off: the message goes out at once and nothing offers undo.
    func testOffSendsAtOnceWithoutAnOffer() async throws {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        model.general.undoSendSeconds = 0
        try await sendOne(model)
        await waitForSleep(sleeper)

        XCTAssertEqual(service.sentUndoSeconds, [0])
        XCTAssertEqual(sleeper.pending, [.zero])
        XCTAssertNil(model.undo.offer)
        XCTAssertNil(model.undo.newest)
        XCTAssertEqual(model.sendFollowUpDelay(undoSeconds: 0), .seconds(55))
    }

    /// A change of the delay leaves a message already queued alone.
    func testChangeAppliesToTheNextSendOnly() async throws {
        let sleeper: ManualSleeper = ManualSleeper()
        let (service, model) = await makeApp(sleeper)
        try await sendOne(model)
        await waitForSleep(sleeper)
        model.general.undoSendSeconds = 30
        XCTAssertEqual(sleeper.pending, [.milliseconds(5500)], "the queued message keeps its 5 seconds")
        XCTAssertEqual(model.undo.history.entries.first?.sendWindow, 5)

        try await sendOne(model)
        XCTAssertEqual(service.sentUndoSeconds, [5, 30])
    }

    /// Each send in the undo history expires after its own delay.
    func testHistoryKeepsEachSendsOwnWindow() {
        var history: UndoHistory = UndoHistory(sendWindow: 5)
        let start: Date = Date(timeIntervalSince1970: 1_700_000_000)
        let slow: UndoOffer = UndoOffer(kind: .send(outboxID: 1), label: "Sending…", accountID: 1)
        let quick: UndoOffer = UndoOffer(kind: .send(outboxID: 2), label: "Sending…", accountID: 1)
        history.push(slow, at: start, sendWindow: 30)
        history.push(quick, at: start)
        XCTAssertEqual(history.newest(now: start.addingTimeInterval(4)), quick)
        XCTAssertEqual(history.newest(now: start.addingTimeInterval(6)), slow, "the default window passed, the long one has not")
        XCTAssertNil(history.newest(now: start.addingTimeInterval(30)))
    }
}
