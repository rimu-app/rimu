import XCTest

@testable import RimuCore
@testable import RimuUI

/// "Move to Spam", "Not Spam" and blocked senders.
@MainActor
final class SpamTests: XCTestCase {
    /// The first account's Inbox.
    private let inbox: Int64 = 10
    /// The first account's Spam folder.
    private let spam: Int64 = 11
    /// A second account's Inbox; that account has no Spam folder.
    private let otherInbox: Int64 = 20

    /// A fake with one account that has a Spam folder and one that has none.
    ///
    /// - Returns: The fake: messages 1 to 4 in the first Inbox, 5 and 6 in
    ///   its Spam folder, 7 in the second account's Inbox.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: spam, accountID: 1, name: "Spam", kind: .junk)
        service.addAccount(id: 2, email: "other@example.com")
        service.addMailbox(id: otherInbox, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4], to: inbox)
        service.addMessages([5, 6], to: spam)
        service.addMessages([7], to: otherInbox)
        return service
    }

    /// Build a model over a fake.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero
        )
        await model.loadInitialState()
        return model
    }

    /// The items of menu lines, `nil` for a separator.
    ///
    /// - Parameter entries: The lines.
    /// - Returns: The items.
    private func items(_ entries: [RowMenuEntry]) -> [RowMenuItem?] {
        entries.map { entry in
            switch entry {
            case .item(let item, _): return item
            case .separator, .reason: return nil
            }
        }
    }

    /// The disabled items of menu lines.
    ///
    /// - Parameter entries: The lines.
    /// - Returns: The items drawn dimmed.
    private func disabled(_ entries: [RowMenuEntry]) -> [RowMenuItem] {
        entries.compactMap { entry in
            switch entry {
            case .item(let item, let enabled): return enabled ? nil : item
            case .separator, .reason: return nil
            }
        }
    }

    // MARK: Move to Spam

    /// The command moves the open conversation to Spam, opens the next row and can be undone.
    func testMoveToSpamRemovesTheRowAndUndoRestoresIt() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: inbox))
        await model.open(2)
        XCTAssertEqual(model.spamTitle, "Move to Spam")
        XCTAssertTrue(model.canPerform(.spam))

        await model.perform(.spam)

        XCTAssertEqual(service.ids(in: inbox), [1, 3, 4])
        XCTAssertEqual(service.ids(in: spam).first, 2)
        XCTAssertEqual(model.list.rows.map(\.id), [1, 3, 4])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Spam")

        await model.perform(.undo)
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 3, 4])
        XCTAssertEqual(service.ids(in: spam), [5, 6])
    }

    /// In a Spam folder the same command reads "Not Spam" and moves the mail to the Inbox.
    func testInSpamTheCommandIsNotSpam() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: spam))
        await model.open(5)
        XCTAssertEqual(model.spamTitle, "Not Spam")
        XCTAssertEqual(model.currentTitle(of: .spam), "Not Spam")
        XCTAssertEqual(model.currentTitle(of: .trash), "Move to Trash")

        await model.perform(.spam)

        XCTAssertEqual(service.ids(in: spam), [6])
        XCTAssertEqual(service.ids(in: inbox).first, 5)
        XCTAssertEqual(model.undo.offer?.label, "Moved to Inbox")
    }

    /// An account without a Spam folder: the command is disabled and says why.
    func testWithoutASpamFolderTheCommandIsDisabled() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: otherInbox))
        await model.open(7)

        XCTAssertFalse(model.canPerform(.spam))
        XCTAssertEqual(model.unavailableReason(.spam), "This account has no Spam folder")
        XCTAssertEqual(model.spamTitle, "Move to Spam")
        await model.perform(.spam)
        XCTAssertEqual(service.ids(in: otherInbox), [7], "nothing moved")
    }

    /// Several selected conversations move together, with one undo and the count in its wording.
    func testASelectionMovesToSpamTogether() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: inbox))
        await model.open(1)
        await model.perform(.toggleSelection)
        await model.perform(.extendSelectionDown)
        XCTAssertEqual(model.list.selectedRows.map(\.id), [1, 2])

        await model.perform(.spam)

        XCTAssertEqual(service.ids(in: inbox), [3, 4])
        XCTAssertEqual(model.undo.offer?.label, "Moved 2 conversations to Spam")
        await model.perform(.undo)
        XCTAssertEqual(Set(service.ids(in: inbox)), [1, 2, 3, 4])
    }

    /// What the command does for rows: by where they are and what their accounts have.
    func testTheActionFollowsTheRows() async {
        let model: AppModel = await makeModel(makeService())
        let sections: [AccountSection] = model.sidebar.sections
        /// A row in a mailbox.
        func row(_ id: UInt64, in mailbox: Int64?) -> MessageRow {
            var row: MessageRow = FakeMailService.row(id: id, read: true)
            row.mailboxId = mailbox
            return row
        }
        /// The resolved state as a comparable pair.
        func state(_ rows: [MessageRow]) -> [String] {
            let got: (action: SpamAction, enabled: Bool) = SpamAction.resolve(rows: rows, in: sections)
            return [got.action.title, got.enabled ? "on" : "off"]
        }
        XCTAssertEqual(state([row(1, in: inbox)]), ["Move to Spam", "on"])
        XCTAssertEqual(state([row(1, in: inbox), row(2, in: inbox)]), ["Move to Spam", "on"])
        XCTAssertEqual(state([row(5, in: spam), row(6, in: spam)]), ["Not Spam", "on"])
        XCTAssertEqual(state([row(1, in: inbox), row(5, in: spam)]), ["Move to Spam", "off"], "a mix is left alone")
        XCTAssertEqual(state([row(7, in: otherInbox)]), ["Move to Spam", "off"], "no Spam folder")
        XCTAssertEqual(state([row(1, in: inbox), row(7, in: otherInbox)]), ["Move to Spam", "off"])
        XCTAssertEqual(state([row(1, in: nil)]), ["Move to Spam", "off"], "no mailbox known")
        XCTAssertEqual(state([]), ["Move to Spam", "off"])
        XCTAssertEqual(BulkAction.spam.label(count: 1), "Moved to Spam")
        XCTAssertEqual(BulkAction.notSpam.label(count: 3), "Moved 3 conversations to Inbox")
    }

    // MARK: Menu

    /// The menu's lines outside Spam, inside Spam, for a blocked sender, for several rows and with no Spam folder.
    func testMenuLines() {
        let outside: [RowMenuEntry] = RowMenu.conversation(
            isRead: true, isStarred: false, usesLabels: false, spam: .moveToSpam, spamEnabled: true, sender: .block)
        XCTAssertEqual(
            items(outside),
            [
                .reply, .replyAll, .forward, nil, .openInNewTab, .openInWindow, nil, .markUnread, .star, nil, .archive, .trash,
                .spam, .snooze, .move, nil, .print, .saveMessage, .showHeaders, .showRawMessage, nil, .blockSender,
            ])
        XCTAssertEqual(disabled(outside), [])

        let inside: [RowMenuEntry] = RowMenu.conversation(
            isRead: true, isStarred: false, usesLabels: true, spam: .notSpam, spamEnabled: true, sender: .unblock)
        XCTAssertEqual(
            Array(items(inside)[10...]),
            [
                .archive, .trash, .notSpam, .snooze, .move, .label, nil, .print, .saveMessage, .showHeaders, .showRawMessage, nil,
                .unblockSender,
            ])

        let own: [RowMenuEntry] = RowMenu.conversation(isRead: true, isStarred: false, usesLabels: false, sender: nil)
        XCTAssertEqual(items(own).last, .showRawMessage, "no sender line for the user's own mail")

        let noFolder: [RowMenuEntry] = RowMenu.conversation(
            isRead: true, isStarred: false, usesLabels: false, spam: .moveToSpam, spamEnabled: false, sender: .block)
        XCTAssertEqual(disabled(noFolder), [.spam], "disabled, not hidden")

        let rows: [MessageRow] = [FakeMailService.row(id: 1, read: false), FakeMailService.row(id: 2, read: true)]
        let several: [RowMenuEntry] = RowMenu.selection(
            BulkActionsState(rows: rows, accountCount: 1), showsLabel: true, spam: .moveToSpam, spamEnabled: true)
        XCTAssertEqual(items(several), [.markRead, .star, nil, .archive, .trash, .spam, .snooze, .move, .label])
        XCTAssertFalse(items(several).contains(.blockSender), "no sender line for several conversations")

        XCTAssertEqual(RowMenuItem.spam.title, "Move to Spam")
        XCTAssertEqual(RowMenuItem.notSpam.title, "Not Spam")
        XCTAssertEqual(RowMenuItem.blockSender.title, "Block Sender")
        XCTAssertEqual(RowMenuItem.unblockSender.title, "Unblock Sender")
        XCTAssertEqual(RowMenuItem.spam.key, "!")
        XCTAssertEqual(RowMenuItem.notSpam.key(in: .appleMail), "⇧⌘J")
        XCTAssertNil(RowMenuItem.blockSender.key)
    }

    /// A row's menu follows its folder, its account and its sender; choosing "Move to Spam" moves it.
    func testARowsMenuFollowsItsFolderAndMovesIt() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: inbox))
        model.openRowMenu(.conversation(3), at: CGPoint(x: 10, y: 10))
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.spam, enabled: true)) ?? false)
        XCTAssertEqual(model.rowMenu?.entries.last, .item(.blockSender, enabled: true))

        await model.chooseRowMenu(.spam)
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 4])
        XCTAssertEqual(model.undo.offer?.label, "Moved to Spam")

        await model.select(.mailbox(id: spam))
        model.openRowMenu(.conversation(5), at: CGPoint(x: 10, y: 10))
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.notSpam, enabled: true)) ?? false)
        model.closeRowMenu()

        await model.select(.mailbox(id: otherInbox))
        model.openRowMenu(.conversation(7), at: CGPoint(x: 10, y: 10))
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.spam, enabled: false)) ?? false)
    }

    // MARK: Block Sender

    /// Blocking from the menu stores the sender, turns the line into "Unblock Sender" and can be undone.
    func testBlockSenderFromTheMenu() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.select(.mailbox(id: inbox))
        model.openRowMenu(.conversation(3), at: CGPoint(x: 10, y: 10))

        await model.chooseRowMenu(.blockSender)

        XCTAssertEqual(service.blockedSenderList, ["sender3@example.com"])
        XCTAssertEqual(model.blockedSenders.addresses, ["sender3@example.com"])
        XCTAssertEqual(model.undo.offer?.label, "Blocked sender3@example.com")
        XCTAssertEqual(service.ids(in: inbox), [1, 2, 3, 4], "mail already here stays")
        if let offer = model.undo.offer {
            XCTAssertFalse(UndoToastStyle.showsInSettings(offer), "shown in the main window")
        }

        model.openRowMenu(.conversation(3), at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(model.rowMenu?.entries.last, .item(.unblockSender, enabled: true))
        await model.chooseRowMenu(.unblockSender)
        XCTAssertEqual(service.blockedSenderList, [])
        XCTAssertEqual(model.undo.offer?.label, "Unblocked sender3@example.com")

        await model.perform(.undo)
        XCTAssertEqual(service.blockedSenderList, ["sender3@example.com"], "undo blocks again")
    }

    /// The user's own addresses are never offered; a failure changes nothing and says so.
    func testOwnAddressesAreNotOfferedAndAFailureIsShown() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        var own: MessageRow = FakeMailService.row(id: 1, read: true)
        own.fromEmail = "Me@Example.com"
        XCTAssertNil(model.senderBlockItem(for: own))
        own.fromEmail = nil
        XCTAssertNil(model.senderBlockItem(for: own))
        own.fromEmail = "Deals@Shop.example"
        XCTAssertEqual(model.blockableSender(of: own), "Deals@Shop.example")
        XCTAssertEqual(model.senderBlockItem(for: own), .block)

        service.failBlockedSenders(with: RimuError.Invalid(message: "disk full"))
        await model.setSenderBlocked("deals@shop.example", blocked: true)
        XCTAssertNil(model.undo.offer)
        XCTAssertTrue(model.notice?.hasPrefix("Block Sender failed:") ?? false)
        XCTAssertTrue(model.blockedSenders.addresses.isEmpty)
    }

    /// `Rémi@` is somebody else than the user's `rémi@`: blocking them never names the user's own address.
    func testBlockSenderKeepsTheSpellingOfTheMailbox() async {
        let service: FakeMailService = makeService()
        service.addAccount(id: 3, email: "rémi@example.test")
        let model: AppModel = await makeModel(service)
        var row: MessageRow = FakeMailService.row(id: 1, read: true)
        row.fromEmail = "rémi@Example.test"
        XCTAssertNil(model.senderBlockItem(for: row), "the user's own")
        row.fromEmail = "Rémi@example.test"
        let sender: String? = model.blockableSender(of: row)
        XCTAssertEqual(sender, "Rémi@example.test")

        await model.setSenderBlocked("Rémi@example.test", blocked: true)
        XCTAssertEqual(service.blockedSenderList, ["Rémi@example.test"])
        XCTAssertEqual(model.senderBlockItem(for: row), .unblock)
        XCTAssertFalse(model.blockedSenders.isBlocked("rémi@example.test"))
        XCTAssertFalse(model.blockedSenders.isBlocked("Re\u{301}mi@example.test"))
        await model.perform(.undo)
        XCTAssertEqual(service.blockedSenderList, [])
    }

    /// Two addresses that differ only in how an accent is typed are two rows, removed and restored one by one.
    func testEachBlockedSenderIsARowOfItsOwn() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let senders: [String] = ["R\u{e9}mi@example.test", "Re\u{301}mi@example.test"]
        for sender in senders {
            await model.setSenderBlocked(sender, blocked: true)
        }
        let rows: [SenderFilter.Row] = SenderFilter.rows(model.blockedSenders.visibleAddresses)
        XCTAssertEqual(Set(rows.map(\.id)).count, 2)
        XCTAssertEqual(rows.map(\.isLast), [false, true])
        await model.removeBlockedSender(senders[0])
        XCTAssertEqual(model.blockedSenders.addresses.map { Array($0.utf8) }, [Array(senders[1].utf8)])
        await model.perform(.undo)
        XCTAssertEqual(model.blockedSenders.addresses.count, 2)
    }

    /// Settings › Rules: Remove unblocks at once with undo in that window; a failure shows the banner.
    func testRemovingABlockedSenderInSettings() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.setSenderBlocked("b@shop.example", blocked: true)
        await model.setSenderBlocked("a@shop.example", blocked: true)
        XCTAssertEqual(model.blockedSenders.addresses, ["a@shop.example", "b@shop.example"])
        XCTAssertTrue(model.blockedSenders.isBlocked("A@Shop.Example"))
        XCTAssertFalse(model.blockedSenders.showsFilterField)

        await model.removeBlockedSender("a@shop.example")
        XCTAssertEqual(model.blockedSenders.addresses, ["b@shop.example"])
        XCTAssertEqual(model.undo.offer?.label, "Unblocked a@shop.example")
        if let offer = model.undo.offer {
            XCTAssertTrue(UndoToastStyle.showsInSettings(offer))
        }
        await model.perform(.undo)
        XCTAssertEqual(model.blockedSenders.addresses, ["a@shop.example", "b@shop.example"])

        service.failBlockedSenders(with: RimuError.Invalid(message: "disk full"))
        await model.removeBlockedSender("b@shop.example")
        XCTAssertEqual(model.blockedSenders.removalFailureBanner?.title, "Couldn't remove b@shop.example")
        service.failBlockedSenders(with: nil)
        await model.retryBlockedSenderRemoval()
        XCTAssertNil(model.blockedSenders.removalFailure)
        XCTAssertEqual(model.blockedSenders.addresses, ["a@shop.example"])
    }

    // MARK: Keys

    /// "!" with the Gmail keys, ⇧⌘J with the Apple Mail and Outlook keys; in the Message menu after Move to Trash.
    func testKeysAndMenuPlace() {
        XCTAssertEqual(KeyboardMap.command(characters: "!", hasCommandLikeModifier: false), .spam)
        XCTAssertEqual(MailCommand.spam.shortcutLabel(in: .gmail), "!")
        XCTAssertEqual(MailCommand.spam.shortcutLabel(in: .appleMail), "⇧⌘J")
        XCTAssertEqual(MailCommand.spam.shortcutLabel(in: .outlook), "⇧⌘J")
        XCTAssertEqual(MailCommand.spam.menuTitle(in: .gmail, title: "Not Spam"), "Not Spam  (!)")
        XCTAssertNotNil(MailCommand.spam.menuShortcut(in: .appleMail))
        let message: [MailCommand] = MailCommand.allCases.filter { $0.group == .message }
        XCTAssertEqual(message.firstIndex(of: .spam), message.firstIndex(of: .trash).map { $0 + 1 })
        XCTAssertEqual(MailCommand.spam.title, "Move to Spam")
    }
}
