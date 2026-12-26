import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The Settings window's models: pane selection, account wording, saving
/// account details, removing an account, appearance preferences, list
/// options and the shortcut table.
@MainActor
final class SettingsTests: XCTestCase {
    // MARK: Panes

    /// Accounts is selected first; every pane, General and Remote content included, can be selected.
    func testPaneSelection() {
        let settings: SettingsModel = SettingsModel()
        XCTAssertEqual(settings.pane, .accounts)
        settings.select(.shortcuts)
        XCTAssertEqual(settings.pane, .shortcuts)
        settings.select(.remoteContent)
        XCTAssertEqual(settings.pane, .remoteContent)
        settings.select(.general)
        XCTAssertEqual(settings.pane, .general)
        XCTAssertEqual(
            SettingsPane.allCases.map(\.title),
            [
                "General", "Accounts", "Rules", "Templates", "Shortcuts", "Appearance", "Reading", "Notifications",
                "Remote content", "Translation",
            ])
        XCTAssertEqual(
            SettingsPane.allCases.map(\.icon),
            [.settings, .mail, .bolt, .book, .keyboard, .sun, .reader, .bell, .shield, .globe])
        XCTAssertEqual(SettingsPane(snapshotName: "rules"), .rules)
        XCTAssertEqual(SettingsPane(snapshotName: "general"), .general)
        XCTAssertEqual(SettingsPane(snapshotName: "appearance"), .appearance)
        XCTAssertEqual(SettingsPane(snapshotName: "remote content"), .remoteContent)
        XCTAssertNil(SettingsPane(snapshotName: "nope"))
    }

    // MARK: Account wording

    /// An account.
    ///
    /// - Parameters:
    ///   - auth: How it signs in.
    ///   - labels: Whether it is Gmail.
    /// - Returns: The account.
    private func account(_ auth: AuthMethod, labels: Bool) -> AccountInfo {
        AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: "", signature: "", canSync: true, auth: auth, usesLabels: labels, addresses: [])
    }

    /// The subtitle names the server kind and sign-in.
    func testAccountSubtitle() {
        XCTAssertEqual(AccountText.subtitle(of: account(.google, labels: true)), "me@example.com · Gmail · Google sign-in")
        XCTAssertEqual(AccountText.subtitle(of: account(.password, labels: true)), "me@example.com · Gmail · app password")
        XCTAssertEqual(AccountText.subtitle(of: account(.password, labels: false)), "me@example.com · IMAP · app password")
        XCTAssertEqual(AccountText.name(of: account(.password, labels: false)), "me@example.com")
    }

    /// A sync records each account's time.
    func testSyncRecordsTimes() async {
        let rig: Rig = await Rig.make()
        XCTAssertNil(rig.model.sync.lastSynced[1])
        await rig.model.syncNow()
        XCTAssertNotNil(rig.model.sync.lastSynced[1])
    }

    // MARK: Saving details

    /// The name saves on commit (and only when changed); the signature after
    /// its debounce. The sidebar then shows the new name.
    func testSaveOnCommit() async throws {
        let rig: Rig = await Rig.make()
        let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .zero))
        XCTAssertEqual(editor.displayName, "Work")
        XCTAssertEqual(editor.email, "me@example.com")

        await editor.commitName()
        XCTAssertTrue(rig.service.accountUpdates.isEmpty, "unchanged: nothing saved")

        editor.displayName = "Office"
        await editor.commitName()
        XCTAssertEqual(rig.service.accountUpdates.last?.displayName, "Office")
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Office")

        editor.setSignature("-- \nGleb")
        await editor.pendingSave?.value
        XCTAssertEqual(rig.service.accountUpdates.last?.signature, "-- \nGleb")
        XCTAssertEqual(rig.service.accountUpdates.last?.displayName, "Office")
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// Something is changed again while its save is under way: what is stored in the end is what was typed last.
    func testTheLastEditOfAnAccountIsStoredLast() async throws {
        let edits: [(call: String, change: @MainActor (AccountEditor, String) async -> Void, stored: (AccountInfo) -> String)] = [
            ("updateAccount", { $0.displayName = $1; await $0.commitName() }, { $0.displayName }),
            ("updateAccount", { $0.setSignature($1); await $0.commitSignature() }, { $0.signature }),
            ("setAccountLabel", { $0.label = $1; await $0.commitLabel() }, { $0.label }),
        ]
        for (call, change, stored) in edits {
            let rig: Rig = await Rig.make()
            let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .seconds(60)))
            rig.service.hold(call, .before)
            let first: Task<Void, Never> = Task { await change(editor, "One") }
            try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
            let second: Task<Void, Never> = Task { await change(editor, "Two") }
            try await Task.sleep(for: .milliseconds(100))
            rig.service.letGo()
            await first.value
            await second.value
            XCTAssertEqual(try rig.service.accounts().first.map(stored), "Two")
            XCTAssertEqual(rig.model.sidebar.accounts.first.map(stored), "Two")
            XCTAssertNil(editor.saveFailure)
        }
    }

    /// Another account is chosen and this one again while its save is under
    /// way: the fields show what was typed last, saved or not, and what is
    /// typed then is what stays.
    func testComingBackToAnAccountGoesOnFromWhatWasTypedLast() async throws {
        let edits: [(call: String, type: @MainActor (AccountEditor, String) -> Void, typed: @MainActor (AccountEditor) -> String,
            commit: @MainActor (AccountEditor) async -> Void, stored: (AccountInfo) -> String)] = [
            ("updateAccount", { $0.displayName = $1 }, { $0.displayName }, { await $0.commitName() }, { $0.displayName }),
            ("updateAccount", { $0.setSignature($1) }, { $0.signature }, { await $0.commitSignature() }, { $0.signature }),
            ("setAccountLabel", { $0.label = $1 }, { $0.label }, { await $0.commitLabel() }, { $0.label }),
        ]
        for (call, type, typed, commit, stored) in edits {
            let rig: Rig = await Rig.make(second: true)
            let left: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .seconds(60)))
            type(left, "Earlier")
            rig.service.hold(call, .before)
            let first: Task<Void, Never> = Task { await commit(left) }
            try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
            type(left, "Typed last")
            XCTAssertEqual(rig.model.accountEditor(for: 2)?.accountID, 2)

            let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .seconds(60)))
            XCTAssertEqual(typed(editor), "Typed last")
            type(editor, "Later")
            let second: Task<Void, Never> = Task { await commit(editor) }
            // The left editor's view goes after the new one is made.
            let third: Task<Void, Never> = Task { await commit(left) }
            try await Task.sleep(for: .milliseconds(100))
            rig.service.letGo()
            await first.value
            await second.value
            await third.value

            XCTAssertEqual(try rig.service.accounts().first.map(stored), "Later")
            XCTAssertEqual(rig.model.sidebar.accounts.first.map(stored), "Later")
            XCTAssertNil(editor.saveFailure)
            let fresh: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1))
            XCTAssertFalse(fresh === editor, "with everything stored, the fields start from the store")
            XCTAssertEqual(typed(fresh), "Later")
        }
    }

    /// Text whose save failed is still there, with its Retry, when the account is chosen again.
    func testAFailedSaveIsStillThereOnComingBack() async throws {
        let rig: Rig = await Rig.make(second: true)
        let left: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1))
        rig.service.failUpdate(with: RimuError.Storage(message: "disk full"))
        left.displayName = "Office"
        await left.commitName()

        let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1))
        XCTAssertEqual(editor.displayName, "Office")
        XCTAssertEqual(editor.saveFailure, .displayName)
        rig.service.failUpdate(with: nil)
        await editor.retrySave()
        XCTAssertNil(editor.saveFailure)
        XCTAssertEqual(rig.model.sidebar.accounts.first?.displayName, "Office")
    }

    /// Settings closes during a save: what was typed last is stored all the same.
    func testClosingSettingsDuringASaveStoresTheLastText() async throws {
        let rig: Rig = await Rig.make()
        var editor: AccountEditor? = rig.model.accountEditor(for: 1, signatureDebounce: .milliseconds(1))
        editor?.displayName = "One"
        rig.service.hold("updateAccount", .before)
        let first: Task<Void, Never>? = editor.map { editor in Task { await editor.commitName() } }
        try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
        editor?.displayName = "Two"
        editor?.setSignature("Last")
        editor = nil
        rig.service.letGo()
        await first?.value
        try await QuickReplyFixtures.waitUntil { rig.model.sidebar.accounts.first?.signature == "Last" }
        XCTAssertEqual(try rig.service.accounts().first?.displayName, "Two")
    }

    /// The account is removed during a save, with another one waiting: nothing of it comes back.
    func testRemovingAnAccountDuringItsSaveBringsNothingBack() async throws {
        let rig: Rig = await Rig.make(second: true)
        let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1))
        let updates: Int = rig.service.accountUpdates.count
        editor.displayName = "One"
        rig.service.hold("updateAccount", .before)
        let first: Task<Void, Never> = Task { await editor.commitName() }
        try await QuickReplyFixtures.waitUntil { rig.service.isHolding }
        editor.displayName = "Two"
        let second: Task<Void, Never> = Task { await editor.commitName() }
        let switched: Task<Void, Never> = Task { await rig.model.changeSignatureChoices(of: 1) { $0.onReplies = false } }
        try await rig.model.removeAccount(1)
        rig.service.letGo()
        await first.value
        await second.value
        await switched.value

        XCTAssertEqual(rig.model.sidebar.accounts.map(\.id), [2])
        XCTAssertNil(rig.model.accountEditor(for: 1))
        XCTAssertTrue(rig.model.settings.failedSignatureEdits.isEmpty)
        XCTAssertEqual(rig.service.accountUpdates.count, updates)
    }

    // MARK: Removing

    /// Removal stops live updates, deletes the account's mail in the core and
    /// its secret, forgets its preferences, closes its tabs and picks another
    /// account in the pane.
    func testRemoveAccount() async throws {
        let rig: Rig = await Rig.make(second: true)
        await rig.model.syncNow()
        XCTAssertTrue(rig.model.push.running.contains(1))
        rig.model.sidebar.toggleExpanded(1)
        rig.model.notificationSettings.setNotifies(false, for: 1)
        await rig.model.openInNewTab(1)
        rig.model.settings.selectAccount(1)

        try await rig.model.removeAccount(1)

        XCTAssertEqual(rig.service.removedAccounts, [1])
        XCTAssertFalse(rig.service.pushing.contains(1), "the core's removal stopped live updates")
        XCTAssertFalse(rig.model.push.running.contains(1))
        XCTAssertEqual(rig.keychain.removed, ["me@example.com"])
        XCTAssertEqual(rig.model.sidebar.accounts.map(\.id), [2])
        XCTAssertFalse(rig.model.sidebar.isExpanded(1))
        XCTAssertTrue(rig.model.notificationSettings.notifies(1), "its mute is forgotten")
        XCTAssertNil(rig.model.sync.lastSynced[1])
        XCTAssertTrue(rig.model.tabs.tabs.isEmpty, "its mail tab closed")
        XCTAssertEqual(rig.model.settings.selectedAccountID, 2)
        XCTAssertFalse(rig.model.wantsOnboardingWindow)
    }

    /// Removing the last account shows the no-account state and opens onboarding.
    func testRemoveLastAccount() async throws {
        let rig: Rig = await Rig.make()
        try await rig.model.removeAccount(1)
        XCTAssertTrue(rig.model.sidebar.accounts.isEmpty)
        XCTAssertEqual(rig.model.list.source, .none)
        XCTAssertNil(rig.model.settings.selectedAccountID)
        XCTAssertTrue(rig.model.wantsOnboardingWindow)
    }

    // MARK: Appearance

    /// Defaults (System, snippets on, grouped by day) and a round trip through the store.
    func testAppearancePreferences() {
        let store: MemoryPreferences = MemoryPreferences()
        let first: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertEqual(first.mode, .system)
        XCTAssertTrue(first.showsIconTitles)
        XCTAssertTrue(first.showsSnippets)
        XCTAssertTrue(first.groupsByDay)
        first.mode = .dark
        first.showsIconTitles = false
        first.showsSnippets = false
        first.groupsByDay = false
        let second: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertEqual(second.mode, .dark)
        XCTAssertFalse(second.showsIconTitles)
        XCTAssertFalse(second.showsSnippets)
        XCTAssertFalse(second.groupsByDay)
        XCTAssertEqual(AppearanceMode.allCases.map(\.title), ["System", "Light", "Dark"])
        XCTAssertNil(AppearanceMode.system.appearanceName)
        XCTAssertEqual(AppearanceMode.light.appearanceName, .aqua)
        XCTAssertEqual(AppearanceMode.dark.appearanceName, .darkAqua)
    }

    /// Without day groups the list is one group with no header; a row
    /// without its snippet is shorter.
    func testListOptions() {
        let rows: [MessageRow] = [FakeMailService.row(id: 1, read: true), FakeMailService.row(id: 2, read: true)]
        let now: Date = Date(timeIntervalSince1970: 1_700_000_000)
        let grouped: [MessageGroup] = MessageGroup.group(rows, now: now, byDay: true)
        XCTAssertNotNil(grouped.first?.title)
        let flat: [MessageGroup] = MessageGroup.group(rows, now: now, byDay: false)
        XCTAssertEqual(flat.count, 1)
        XCTAssertNil(flat[0].title)
        XCTAssertEqual(flat[0].rows.map(\.id), [1, 2])
        XCTAssertEqual(MessageRowView.minimumHeight(showsSnippet: true), 76)
        XCTAssertLessThan(MessageRowView.minimumHeight(showsSnippet: false), 76)
    }

    /// "Remove account…" is a Ghost button with a status/danger label.
    func testDestructiveGhost() {
        let style: RimuButton.Style = RimuButton.Style(kind: .ghost, isSelected: false, isDestructive: true)
        XCTAssertEqual(style.label, Palette.danger)
        XCTAssertEqual(style.fill, Color.clear)
    }

    // MARK: Shortcuts
}

/// A model over the fake service with a fake Keychain.
@MainActor
struct Rig {
    /// The fake core.
    let service: FakeMailService
    /// The fake Keychain.
    let keychain: RemovingKeychain
    /// The model.
    let model: AppModel

    /// Build a rig: account 1 ("Work") with an inbox of one message; optionally account 2.
    ///
    /// - Parameter second: Whether to add a second account.
    /// - Returns: The rig, with its initial state loaded.
    static func make(second: Bool = false) async -> Rig {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        if second {
            service.addAccount(id: 2, email: "home@example.com", displayName: "Home")
            service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        }
        let keychain: RemovingKeychain = RemovingKeychain()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory,
                writer: { _, _, _ in },
                remover: { _, account in keychain.remove(account) },
                keychain: { _, _ in "secret" }
            ),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return Rig(service: service, keychain: keychain, model: model)
    }
}

/// Records Keychain removals.
final class RemovingKeychain: @unchecked Sendable {
    /// Guards `removed`.
    private let lock: NSLock = NSLock()
    /// Accounts whose item was removed.
    private var storage: [String] = []

    /// Accounts whose item was removed, in order.
    var removed: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    /// Record a removal.
    ///
    /// - Parameter account: The Keychain account (the e-mail address).
    func remove(_ account: String) {
        lock.lock()
        storage.append(account)
        lock.unlock()
    }
}
