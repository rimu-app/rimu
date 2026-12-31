import AppKit
import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The designs that answered the gap list: account sync wording, the remove
/// dialog and its failure, save failures, banners, the shortcut table, the
/// status line, "You" and "Draft" senders, list keys and the drop highlight.
@MainActor
final class DesignGapTests: XCTestCase {
    // MARK: Sync wording

    /// US English in UTC, so dates read as in the design.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    /// The status for a last sync some seconds before `now`.
    ///
    /// - Parameters:
    ///   - seconds: How long ago it synced.
    ///   - now: The current time.
    /// - Returns: The text.
    private func synced(_ seconds: TimeInterval, now: Date) -> String {
        AccountText.status(
            AccountSyncFacts(lastSynced: now.addingTimeInterval(-seconds)), now: now, calendar: calendar,
            locale: Locale(identifier: "en_US")
        ).text
    }

    /// Every form of the design, in its order of precedence.
    func testSyncWording() {
        let now: Date = ISO8601DateFormatter().date(from: "2026-11-29T15:00:00Z") ?? Date()
        let locale: Locale = Locale(identifier: "en_US")
        XCTAssertEqual(synced(30, now: now), "Synced just now")
        XCTAssertEqual(synced(60, now: now), "Synced 1 min ago")
        XCTAssertEqual(synced(12 * 60, now: now), "Synced 12 min ago")
        XCTAssertEqual(synced(59 * 60 + 59, now: now), "Synced 59 min ago")
        XCTAssertEqual(synced(3600, now: now), "Synced 1 h ago")
        XCTAssertEqual(synced(2 * 3600, now: now), "Synced 2 h ago")
        XCTAssertEqual(synced(23 * 3600, now: now), "Synced 23 h ago")
        XCTAssertEqual(synced(26 * 3600, now: now), "Synced yesterday")
        XCTAssertEqual(synced(2 * 86400, now: now), "Synced Nov 27")
        XCTAssertEqual(AccountText.status(AccountSyncFacts(), now: now, calendar: calendar, locale: locale).text, "Not synced yet")
        let lastSynced: Date = now.addingTimeInterval(-60)
        XCTAssertEqual(
            AccountText.status(AccountSyncFacts(isSyncing: true, lastSynced: lastSynced), now: now, calendar: calendar, locale: locale),
            .syncing)
        XCTAssertEqual(AccountStatus.syncing.text, "Syncing…")
        XCTAssertEqual(
            AccountText.status(AccountSyncFacts(isOffline: true, lastSynced: lastSynced), now: now, calendar: calendar, locale: locale),
            .offline)
        XCTAssertEqual(AccountStatus.offline.text, "Offline")
        XCTAssertEqual(
            AccountText.status(AccountSyncFacts(failed: true, lastSynced: lastSynced), now: now, calendar: calendar, locale: locale),
            .syncFailed)
        XCTAssertEqual(AccountStatus.syncFailed.text, "Sync failed")
        XCTAssertEqual(
            AccountText.status(
                AccountSyncFacts(signInFailed: true, isSyncing: true, isOffline: true, failed: true), now: now, calendar: calendar,
                locale: locale),
            .signInExpired)
        XCTAssertEqual(AccountStatus.signInExpired.text, "Sign-in expired")
        XCTAssertTrue(AccountStatus.signInExpired.isProblem)
        XCTAssertTrue(AccountStatus.syncFailed.isProblem)
        XCTAssertFalse(AccountStatus.offline.isProblem)
        XCTAssertFalse(AccountStatus.notSyncedYet.isProblem)
    }

    /// The coordinator's states feed the wording: a refused sign-in, an
    /// unreachable server, any other failure, and a successful round.
    func testSyncFactsFromTheCoordinator() async {
        let rig: Rig = await Rig.make(second: true)
        XCTAssertEqual(rig.model.accountStatus(1), .notSyncedYet)
        rig.service.failSync(with: RimuError.Network(message: "down"), for: 2)
        await rig.model.syncNow()
        XCTAssertEqual(rig.model.accountStatus(1), .syncedJustNow)
        XCTAssertEqual(rig.model.accountStatus(2), .offline)
        rig.service.failSync(with: RimuError.Storage(message: "disk"), for: 2)
        await rig.model.syncNow()
        XCTAssertEqual(rig.model.accountStatus(2), .syncFailed)
        rig.service.failSync(with: RimuError.Login(message: "no"), for: 2)
        await rig.model.syncNow()
        XCTAssertEqual(rig.model.accountStatus(2), .signInExpired)
    }

    // MARK: Removing

    /// The dialog: asking shows it for that account, Cancel hides it,
    /// confirming removes the account; the last one asks Settings to close.
    func testRemoveDialog() async {
        let rig: Rig = await Rig.make(second: true)
        let settings: SettingsModel = rig.model.settings
        rig.model.askToRemove(1)
        XCTAssertEqual(settings.removalRequest?.accountID, 1)
        XCTAssertNil(settings.removalRequest?.draftsText, "no draft is open: the dialog says nothing of drafts")
        XCTAssertNil(settings.removalRequest?.keepTitle)
        settings.cancelRemoval()
        XCTAssertNil(settings.removalRequest)
        let cancelled: RemovalOutcome = await rig.model.confirmRemoval()
        XCTAssertEqual(cancelled, .notRemoved)

        rig.model.askToRemove(1)
        let outcome: RemovalOutcome = await rig.model.confirmRemoval()
        XCTAssertEqual(outcome, .removed)
        XCTAssertNil(settings.removalRequest)
        XCTAssertEqual(rig.service.removedAccounts, [1])

        rig.model.askToRemove(2)
        let last: RemovalOutcome = await rig.model.confirmRemoval()
        XCTAssertEqual(last, .removedLast, "Settings closes and onboarding shows")
        XCTAssertTrue(rig.model.wantsOnboardingWindow)
    }

    /// A failed removal changes nothing and shows "Couldn't remove <Account>";
    /// Retry tries again.
    func testRemovalFailure() async {
        let rig: Rig = await Rig.make(second: true)
        rig.service.failRemove(with: RimuError.Storage(message: "locked"))
        rig.model.askToRemove(1)
        let outcome: RemovalOutcome = await rig.model.confirmRemoval()
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(rig.model.sidebar.accounts.map(\.id), [1, 2])
        XCTAssertEqual(rig.model.settings.removalFailure, RemovalFailure(accountID: 1, name: "Work"))
        XCTAssertEqual(rig.model.settings.removalFailure?.banner.title, "Couldn't remove Work")
        XCTAssertEqual(rig.model.settings.removalFailure?.banner.detail, "Nothing was changed.")
        XCTAssertEqual(rig.model.settings.removalFailure?.banner.action, "Retry")
        XCTAssertEqual(rig.model.settings.removalFailure?.banner.kind, .danger)

        rig.service.failRemove(with: nil)
        let retried: RemovalOutcome = await rig.model.retryRemoval()
        XCTAssertEqual(retried, .removed)
        XCTAssertNil(rig.model.settings.removalFailure)
        XCTAssertEqual(rig.model.sidebar.accounts.map(\.id), [2])
    }

    /// The dialog's wording.
    func testRemoveDialogText() {
        XCTAssertEqual(RemoveAccountText.title(name: "Work"), "Remove Work?")
        XCTAssertEqual(RemoveAccountText.body, "Its mail and drafts are deleted from this Mac. Nothing changes on the server.")
    }

    // MARK: Saving

    /// A failed save keeps the typed text and names the field; Retry saves it.
    func testSaveFailure() async throws {
        let rig: Rig = await Rig.make()
        let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .zero))
        rig.service.failUpdate(with: RimuError.Storage(message: "disk"))
        editor.displayName = "Office"
        await editor.commitName()
        XCTAssertEqual(editor.saveFailure, .displayName)
        XCTAssertEqual(editor.saveFailure?.banner.title, "Couldn't save the name")
        XCTAssertEqual(editor.displayName, "Office", "the field keeps the typed text")
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Work")

        editor.setSignature("-- \nG")
        await editor.pendingSave?.value
        XCTAssertEqual(editor.saveFailure, .displayName, "the name is still unsaved")

        rig.service.failUpdate(with: nil)
        await editor.retrySave()
        XCTAssertNil(editor.saveFailure)
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Office")
        XCTAssertEqual(rig.service.accountUpdates.last?.signature, "-- \nG")

        rig.service.failUpdate(with: RimuError.Storage(message: "disk"))
        editor.setSignature("x")
        await editor.pendingSave?.value
        XCTAssertEqual(editor.saveFailure, .signature)
        XCTAssertEqual(editor.saveFailure?.banner.title, "Couldn't save the signature")
    }

    // MARK: Banners

    /// The two kinds of the "Banners" card.
    func testBannerKinds() {
        let info: BannerStyle = BannerStyle(kind: .info)
        XCTAssertEqual(info.fill, Palette.inset)
        XCTAssertEqual(info.icon, .bell)
        XCTAssertEqual(info.title, Palette.textPrimary)
        XCTAssertEqual(info.action, Palette.textAccent)
        let danger: BannerStyle = BannerStyle(kind: .danger)
        XCTAssertEqual(danger.fill, Palette.dangerSoft)
        XCTAssertEqual(danger.icon, .alert)
        XCTAssertEqual(danger.title, Palette.danger)
        XCTAssertEqual(danger.action, Palette.danger)
        XCTAssertEqual(NotificationsPane.offBanner.title, "Notifications are off in System Settings")
        XCTAssertEqual(NotificationsPane.offBanner.detail, "Turn them on to get banners.")
        XCTAssertEqual(NotificationsPane.offBanner.action, "Open")
    }

    // MARK: Shortcuts

    /// The frame's rows and order, without the shortcuts the app lacks; every key is bound.
    func testShortcutTable() {
        let groups: [ShortcutGroup] = ShortcutTable.groups
        XCTAssertEqual(groups.map(\.title), ["Navigate", "Act", "Write"])
        XCTAssertEqual(
            groups.flatMap(\.rows).map(\.label),
            [
                "Next / previous conversation", "Expand / collapse conversation", "Next / previous message",
                "Last / first message", "Open conversation",
                "Open in a new tab", "Switch tab", "Close tab", "Go to Inbox", "Receive mail", "Search",
                "From search to results", "Save search",
                "Find in message", "Command palette",
                "Archive", "Delete", "Move to Spam / Not Spam", "Snooze / Unsnooze", "Reply / reply all / forward", "Compose", "Star", "Select",
                "Extend selection",
                "Select all", "Move", "Label", "Mark read / unread", "Print / print conversation", "Copy message / conversation as Markdown", "Save message",
                "Show headers / raw message", "Undo",
                "Send", "Preview", "Encrypt", "Zen mode",
            ])
        XCTAssertEqual(groups[0].rows[0].keys, ["j", "k", "↓", "↑"])
        XCTAssertEqual(groups[0].rows[4].keys, ["o"])
        XCTAssertEqual(groups[0].rows[5].keys, ["⇧ O", "⌘ Enter"], "⌘ Enter opens a selected search result in a tab")
        XCTAssertTrue(KeyCommandMonitor.opensResultInTab(characters: "\r", modifiers: [.command]))
        XCTAssertTrue(KeyCommandMonitor.opensResultInTab(characters: "\u{3}", modifiers: [.command, .numericPad, .function]), "keypad Enter")
        XCTAssertFalse(KeyCommandMonitor.opensResultInTab(characters: "\r", modifiers: []), "Enter keeps its behaviour")
        XCTAssertFalse(KeyCommandMonitor.opensResultInTab(characters: "\r", modifiers: [.command, .shift]))
        XCTAssertEqual(groups[0].rows[6].keys, ["⌘1–9"])
        XCTAssertEqual(groups[0].rows[8].keys, ["g", "i"])
        XCTAssertEqual(groups[0].rows[3].keys, ["⇧ N", "⇧ P"])
        XCTAssertEqual(groups[1].rows.last?.keys, ["z", "⌘Z"])
        XCTAssertEqual(
            groups[1].rows.dropFirst(7).dropLast().map(\.keys),
            [
                ["x"], ["⇧ j", "⇧ k"], ["⌘A"], ["v"], ["l"], ["⇧ I", "⇧ U"], ["⌘P", "⌥⌘P"], ["⇧⌘C", "⌥⌘C"], ["⇧⌘S"], ["⇧⌘H", "⌥⌘U"],
            ])
        XCTAssertTrue(KeyCommandMonitor.selectsAll(characters: "a", modifiers: [.command], isTyping: false))
        XCTAssertFalse(KeyCommandMonitor.selectsAll(characters: "a", modifiers: [.command], isTyping: true), "text fields keep ⌘A")
        for key in ["x", "v", "J", "K", "z"] {
            XCTAssertNil(KeyCommandMonitor.command(characters: key, modifiers: [], isTyping: true), "typing keeps \(key)")
        }
        XCTAssertEqual(MessageListKeys.command(for: .downArrow, shift: true), .extendSelectionDown)
        XCTAssertEqual(MessageListKeys.command(for: .upArrow, shift: true), .extendSelectionUp)
        XCTAssertEqual(groups[2].rows.map(\.keys), [["⌘ Enter"], ["⌘ P"], ["⌥⌘E"], ["⌘ ."]])
        for row in groups.flatMap(\.rows) {
            XCTAssertTrue(ShortcutTable.isBound(row), row.label)
        }
    }

    /// Up and Down in the list move like k and j.
    func testListArrows() {
        XCTAssertEqual(MessageListKeys.command(for: .downArrow), .next)
        XCTAssertEqual(MessageListKeys.command(for: .upArrow), .previous)
        XCTAssertNil(MessageListKeys.command(for: .leftArrow))
    }

    // MARK: Status line

    /// A refused sign-in is one row of two lines, the account's name and
    /// then "Sign-in expired" with no name in front; the live-update
    /// "Sign-in failed" line is then not repeated.
    func testStatusLineSignIn() {
        XCTAssertEqual(StatusLine.signInState, "Sign-in expired")
        XCTAssertEqual(StatusLine.accountRowHeight, 41, "padding 6 + two 14 pt lines 1 apart + padding 6")
        XCTAssertEqual(StatusLine.accountIconSize, 14, "the alert icon replaces the 6 pt dot")
        XCTAssertEqual(StatusLine.accountRowLabel(account: "Rimu OSS", state: StatusLine.signInState), "Rimu OSS, Sign-in expired")
        XCTAssertNil(StatusLine.separatePushStatus(push: "Sign-in failed", sync: "Synced", signInShown: true))
        XCTAssertEqual(StatusLine.separatePushStatus(push: "Offline, retrying in 5 s", sync: "Synced", signInShown: true), "Offline, retrying in 5 s")
        XCTAssertEqual(StatusLine.separatePushStatus(push: "Sign-in failed", sync: "Synced", signInShown: false), "Sign-in failed")
    }

    // MARK: Senders

    /// "You" for the user's own messages, "Draft" for messages in a Drafts mailbox.
    func testSenderNames() {
        var mine: MessageRow = FakeMailService.row(id: 1, read: true)
        mine.fromEmail = "ME@example.com"
        let theirs: MessageRow = FakeMailService.row(id: 2, read: true)
        let own: OwnAddresses = ["me@example.com"]
        XCTAssertEqual(MessageFormatting.sender(of: mine, ownAddresses: own), "You")
        XCTAssertEqual(MessageFormatting.sender(of: theirs, ownAddresses: own), "Sender 2")
        XCTAssertEqual(ThreadChildRow.label(of: theirs, ownAddresses: own, isDraft: true), .draft)
        XCTAssertEqual(ThreadChildRow.label(of: mine, ownAddresses: own, isDraft: false), .sender("You"))
    }

    // MARK: Drop highlight

    /// Only file drags light the editor up.
    func testDropHighlight() {
        let file: DroppedFile = DroppedFile(url: URL(fileURLWithPath: "/tmp/a.pdf"), type: .pdf)
        XCTAssertTrue(ComposeDropPlan.forEditor(DragContents(files: [file], hasImageData: false)).highlightsEditor)
        XCTAssertFalse(ComposeDropPlan.forEditor(DragContents(files: [], hasImageData: true)).highlightsEditor)
        XCTAssertFalse(ComposeDropPlan.forEditor(DragContents(files: [], hasImageData: false)).highlightsEditor)
    }
}
