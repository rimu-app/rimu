import Foundation
import ShideCore
import SwiftUI
import XCTest

@testable import ShideUI

/// The Settings window's models: pane selection, account wording, saving
/// account details, removing an account, appearance preferences, list
/// options and the shortcut table.
@MainActor
final class SettingsTests: XCTestCase {
    // MARK: Panes

    /// Accounts is selected first; Content policy cannot be selected.
    func testPaneSelection() {
        let settings: SettingsModel = SettingsModel()
        XCTAssertEqual(settings.pane, .accounts)
        settings.select(.shortcuts)
        XCTAssertEqual(settings.pane, .shortcuts)
        settings.select(.contentPolicy)
        XCTAssertEqual(settings.pane, .shortcuts, "not built")
        XCTAssertEqual(SettingsPane.allCases.map(\.title), ["Accounts", "Shortcuts", "Appearance", "Notifications", "Content policy"])
        XCTAssertEqual(SettingsPane.allCases.map(\.icon), [.mail, .keyboard, .sun, .bell, .shield])
        XCTAssertEqual(SettingsPane.allCases.filter(\.isSelectable), [.accounts, .shortcuts, .appearance, .notifications])
        XCTAssertEqual(SettingsPane(snapshotName: "appearance"), .appearance)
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
        AccountInfo(id: 1, email: "me@example.com", displayName: "", signature: "", canSync: true, auth: auth, usesLabels: labels)
    }

    /// The subtitle names the server kind and sign-in.
    func testAccountSubtitle() {
        XCTAssertEqual(AccountText.subtitle(of: account(.google, labels: true)), "me@example.com · Gmail · OAuth")
        XCTAssertEqual(AccountText.subtitle(of: account(.password, labels: true)), "me@example.com · Gmail · app password")
        XCTAssertEqual(AccountText.subtitle(of: account(.password, labels: false)), "me@example.com · IMAP · app password")
        XCTAssertEqual(AccountText.name(of: account(.password, labels: false)), "me@example.com")
    }

    /// The status: a refused sign-in first, then how long ago it synced.
    func testAccountStatus() {
        let now: Date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AccountText.status(signInFailed: true, lastSynced: now, now: now), .signInExpired)
        XCTAssertEqual(AccountStatus.signInExpired.text, "Sign-in expired")
        XCTAssertTrue(AccountStatus.signInExpired.isProblem)
        XCTAssertEqual(AccountText.status(signInFailed: false, lastSynced: now.addingTimeInterval(-59), now: now)?.text, "Synced just now")
        XCTAssertEqual(AccountText.status(signInFailed: false, lastSynced: now.addingTimeInterval(-60), now: now)?.text, "Synced 1 min ago")
        XCTAssertEqual(AccountText.status(signInFailed: false, lastSynced: now.addingTimeInterval(-150), now: now)?.text, "Synced 2 min ago")
        XCTAssertEqual(AccountText.status(signInFailed: false, lastSynced: now.addingTimeInterval(-7200), now: now)?.text, "Synced 120 min ago")
        XCTAssertNil(AccountText.status(signInFailed: false, lastSynced: nil, now: now))
        XCTAssertFalse(AccountStatus.synced(minutesAgo: 2).isProblem)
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
        XCTAssertTrue(rig.service.calls.contains("stopPush"))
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
        XCTAssertEqual(first.theme, .system)
        XCTAssertTrue(first.showsSnippets)
        XCTAssertTrue(first.groupsByDay)
        first.theme = .dark
        first.showsSnippets = false
        first.groupsByDay = false
        let second: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertEqual(second.theme, .dark)
        XCTAssertFalse(second.showsSnippets)
        XCTAssertFalse(second.groupsByDay)
        XCTAssertEqual(Theme.allCases.map(\.title), ["System", "Light", "Dark"])
        XCTAssertNil(Theme.system.appearanceName)
        XCTAssertEqual(Theme.light.appearanceName, .aqua)
        XCTAssertEqual(Theme.dark.appearanceName, .darkAqua)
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
        let style: ShideButton.Style = ShideButton.Style(kind: .ghost, isSelected: false, isDestructive: true)
        XCTAssertEqual(style.label, Palette.danger)
        XCTAssertEqual(style.fill, Color.clear)
    }

    // MARK: Shortcuts

    /// Every row's keys really are bound to its action.
    func testShortcutTableTellsTheTruth() {
        let groups: [ShortcutGroup] = ShortcutTable.groups
        XCTAssertEqual(groups.map(\.title), ["Navigate", "Act", "Write"])
        for row in groups.flatMap(\.rows) {
            XCTAssertTrue(ShortcutTable.isBound(row), row.label)
        }
        XCTAssertEqual(
            groups.flatMap(\.rows).map(\.label),
            [
                "Next / previous conversation", "Open in a new tab", "Switch tab", "Close tab", "Search", "Command palette",
                "Archive", "Delete", "Reply / reply all / forward", "Compose", "Star", "Undo",
                "Send", "Toggle Zen mode", "Toggle preview",
            ])
        XCTAssertEqual(groups[1].rows.last?.keys, [.key("⌘Z")], "the app's undo key")
    }
}

/// A model over the fake service with a fake Keychain.
@MainActor
private struct Rig {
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
private final class RemovingKeychain: @unchecked Sendable {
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
