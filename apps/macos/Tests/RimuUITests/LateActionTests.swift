import RimuCore
import XCTest

@testable import RimuUI

/// Commands and searches that end after something else was chosen: they
/// change what they were given for, and leave the later choice in front.
/// Each is also tried ending first, which has to come to the same.
@MainActor
final class LateActionTests: XCTestCase, SpotlightPicking {
    /// A command that takes a conversation away.
    private enum Command: CaseIterable {
        case archive
        case snooze
        case move
        case moveToNewFolder
    }

    /// The Inbox with messages 5 and 9 in conversations of their own
    /// (threads 500 and 900) next to 1 and 2 (thread 100).
    ///
    /// - Parameter searchDebounce: The pause between typing and searching.
    /// - Returns: The fake and a model that shows All inboxes.
    private func makeInbox(searchDebounce: Duration = .zero) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = QuickReplyFixtures.makeMailboxService()
        for id in [UInt64(5), 9] {
            service.addMessages([id], to: 10, read: true)
            service.setThread([id], threadId: Int64(id) * 100)
        }
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service, searchDebounce: searchDebounce, password: "test")
        await model.loadInitialState()
        return (service, model)
    }

    /// Have the service call a command makes wait.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - hold: What it waits for; `nil` for nothing any more.
    ///   - service: The fake.
    private func hold(_ command: Command, with hold: HeldCall?, in service: FakeMailService) {
        let hook: (@Sendable () -> Void)? = hold.map { hold in { @Sendable in hold.wait() } }
        switch command {
        case .archive:
            service.archiveThreadHook = hook
        case .snooze:
            service.snoozeThreadHook = hook
        case .move:
            service.moveThreadHook = hook
        case .moveToNewFolder:
            service.createMailboxHook = hook
        }
    }

    /// Give a command for the conversation in front.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - model: The model.
    private func give(_ command: Command, in model: AppModel) async throws {
        switch command {
        case .archive:
            await model.perform(.archive)
        case .snooze:
            await model.snoozeTargets(until: Date(timeIntervalSinceNow: 86_400), on: model.commandTarget())
        case .move:
            await model.perform(.move)
            await model.choose(.destination(MoveDestination(mailboxID: 30, title: "Archive", icon: .folder)))
        case .moveToNewFolder:
            await model.perform(.move)
            await model.choose(.create(name: "New"))
        }
    }

    /// Message 5, in a tab or in the mailbox tab, is taken away by a
    /// command, and message 2, or message 5 itself, is picked in Spotlight
    /// while that is under way or after it. The pick is in front and is
    /// answered, and message 5 is open only when it was picked.
    func testACommandThatEndsLateLeavesThePickInFront() async throws {
        for (command, inTab) in Command.allCases.flatMap({ [($0, true), ($0, false)] }) {
            for (picked, commandEndsFirst) in [(UInt64(2), false), (2, true), (5, false), (5, true)]
            // The fake does not know an archived message any more.
            where !(command == .archive && picked == 5 && commandEndsFirst) {
                let name: String = "\(command), in a tab: \(inTab), \(picked) picked, the command ends first: \(commandEndsFirst)"
                let (service, model): (FakeMailService, AppModel) = await makeInbox()
                await pick(9, in: model)
                if inTab {
                    await pick(5, in: model)
                } else {
                    model.tabs.selectMailbox()
                    await model.open(5)
                }
                let held: HeldCall = HeldCall()
                hold(command, with: held, in: service)
                let given: Task<Void, Error> = Task { @MainActor in try await self.give(command, in: model) }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                hold(command, with: nil, in: service)
                if commandEndsFirst {
                    held.release()
                    try await given.value
                }
                await pick(picked, in: model)
                held.release()
                try await given.value

                XCTAssertNil(model.notice, name)
                XCTAssertEqual(model.tabs.tabs.map(\.threadID), [900, picked == 5 ? 500 : 100], name)
                XCTAssertEqual(model.activeReader.replyTargetID, picked, name)
                if model.activeReader.replyTargetID == picked {
                    try await assertReplyGoes(to: picked, from: model, service, name)
                }
            }
        }
    }

    /// The Move picker or the Snooze menu is open for message 5 when
    /// message 2 is picked; what is chosen there then closes the tab of
    /// message 5 only.
    func testAMenuOpenDuringAPickActsOnItsOwnTab() async throws {
        for (snoozes, inTab) in [(false, true), (true, true), (false, false), (true, false)] {
            let name: String = "snoozes: \(snoozes), in a tab: \(inTab)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            if inTab {
                await pick(5, in: model)
            } else {
                await model.open(5)
            }
            await model.perform(snoozes ? .snooze : .move)
            await pick(2, in: model)
            if snoozes {
                await model.chooseSnooze(until: Date(timeIntervalSinceNow: 86_400))
            } else {
                await model.choose(.destination(MoveDestination(mailboxID: 30, title: "Archive", icon: .folder)))
            }

            XCTAssertEqual(model.tabs.tabs.map(\.threadID), [100], name)
            try await assertReplyGoes(to: 2, from: model, service, name)
        }
    }

    /// The Move picker or the Snooze menu is open in the tab of message 5,
    /// and another tab and then this one are chosen before something is
    /// chosen there: that came last, so the tab closes.
    func testAMenuUsedAfterItsTabWasChosenAgainClosesIt() async throws {
        for snoozes in [false, true] {
            let (_, model): (FakeMailService, AppModel) = await makeInbox()
            await pick(2, in: model)
            await pick(5, in: model)
            await model.perform(snoozes ? .snooze : .move)
            XCTAssertTrue(model.handleTabKey(.select(2)))
            XCTAssertTrue(model.handleTabKey(.select(3)))
            if snoozes {
                await model.chooseSnooze(until: Date(timeIntervalSinceNow: 86_400))
            } else {
                await model.choose(.destination(MoveDestination(mailboxID: 30, title: "Archive", icon: .folder)))
            }

            XCTAssertEqual(model.tabs.tabs.map(\.threadID), [100], "snoozes: \(snoozes)")
        }
    }

    /// Message 5 in the mailbox tab is taken away, and message 9 is opened
    /// there meanwhile or after it: message 9 stays open.
    func testACommandThatEndsLateLeavesTheRowOpenedAfterIt() async throws {
        for command in Command.allCases {
            for commandEndsFirst in [false, true] {
                let name: String = "\(command), the command ends first: \(commandEndsFirst)"
                let (service, model): (FakeMailService, AppModel) = await makeInbox()
                await model.open(5)
                let held: HeldCall = HeldCall()
                hold(command, with: held, in: service)
                let given: Task<Void, Error> = Task { @MainActor in try await self.give(command, in: model) }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                hold(command, with: nil, in: service)
                if commandEndsFirst {
                    held.release()
                    try await given.value
                }
                await model.open(9)
                held.release()
                try await given.value

                XCTAssertFalse(model.list.rows.contains { $0.id == 5 }, name)
                XCTAssertEqual(model.list.selectedID, 9, name)
                XCTAssertEqual(model.reader.replyTargetID, 9, name)
                if model.reader.replyTargetID == 9 {
                    try await assertReplyGoes(to: 9, from: model, service, name)
                }
            }
        }
    }

    /// The only message of a folder is archived: nothing is open then.
    func testArchivingTheLastRowEmptiesTheReadingPane() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeInbox()
        service.addMailbox(id: 40, accountID: 1, name: "Project", kind: .folder)
        service.addMessages([6], to: 40, read: true)
        await model.sidebar.load()
        await model.selectMailbox(40)
        await model.open(6)
        await model.perform(.archive)

        XCTAssertTrue(model.list.rows.isEmpty)
        XCTAssertNil(model.reader.state.row)
    }

    /// The archiving of message 5 is taken back, and message 9 is opened
    /// before that has ended: message 9 stays open, and message 5 is in the
    /// list again. With nothing opened, message 5 is open again.
    func testAnUndoThatEndsLateLeavesTheRowOpenedAfterIt() async throws {
        for opens in [true, false] {
            let name: String = "opens another: \(opens)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            await model.open(5)
            await model.perform(.archive)
            let held: HeldCall = HeldCall()
            service.undoAllHook = { held.wait() }
            let undone: Task<Void, Never> = Task { @MainActor in await model.perform(.undo) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            if opens {
                await model.open(9)
            }
            held.release()
            await undone.value

            XCTAssertTrue(model.list.rows.contains { $0.id == 5 }, name)
            XCTAssertEqual(model.list.selectedID, opens ? 9 : 5, name)
            XCTAssertEqual(model.reader.replyTargetID, opens ? 9 : 5, name)
        }
    }

    /// Message 2 is picked while message 6 is in front in a tab, `p` is
    /// pressed there or not, and the folder of that tab is deleted. The
    /// pick comes in front only without the key, though the tab it was
    /// pressed in is gone.
    func testAKeyPressCountsAfterItsTabIsGone() async throws {
        for (presses, pickEndsFirst) in [(true, false), (true, true), (false, false), (false, true)] {
            let name: String = "presses p: \(presses), the pick ends first: \(pickEndsFirst)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            service.addMailbox(id: 40, accountID: 1, name: "Project", kind: .folder)
            service.addMessages([6, 7], to: 40, read: true)
            service.setThread([6, 7], threadId: 600)
            for id in [UInt64(6), 7] {
                service.updateMessage(id) { $0.date = 1_000 + Int64(id) }
            }
            await model.sidebar.load()
            await pick(9, in: model)
            await pick(7, in: model)
            let held: HeldCall = HeldCall()
            service.messageRowHook = { held.wait() }
            let picked: Task<Void, Never> = Task { @MainActor in await self.pick(2, in: model) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.messageRowHook = nil
            if presses {
                await model.perform(.previousInThread)
                XCTAssertEqual(model.activeReader.focusedID, 6, name)
            }
            if pickEndsFirst {
                held.release()
                await picked.value
            }
            service.removeMailbox(id: 40)
            await model.sidebar.load()
            held.release()
            await picked.value

            XCTAssertNil(model.tabs.tab(forThread: 600), name)
            XCTAssertEqual(model.activeReader.replyTargetID, presses ? 9 : 2, name)
            try await assertReplyGoes(to: presses ? 9 : 2, from: model, service, name)
        }
    }

    /// A query typed while the app starts, or while the shown folder is
    /// deleted, is still searched for, and clearing it shows the mailbox
    /// that was chosen for the user meanwhile.
    func testAQueryTypedBeforeTheMailboxChangesIsSearchedFor() async throws {
        for starts in [true, false] {
            let name: String = "starts: \(starts)"
            let service: FakeMailService = QuickReplyFixtures.makeMailboxService()
            service.addMailbox(id: 40, accountID: 1, name: "Project", kind: .folder)
            let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service, searchDebounce: .milliseconds(120))
            if starts {
                let held: HeldCall = HeldCall()
                service.savedSearchesHook = { held.wait() }
                let started: Task<Void, Never> = Task { @MainActor in await model.loadInitialState() }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                model.updateSearch("tomorrow")
                held.release()
                await started.value
            } else {
                await model.loadInitialState()
                await model.selectMailbox(40)
                model.updateSearch("tomorrow")
                service.removeMailbox(id: 40)
                await model.sidebar.load()
            }
            XCTAssertEqual(model.searchText, "tomorrow", name)
            await model.searchTask?.value

            XCTAssertEqual(model.searchText, "tomorrow", name)
            XCTAssertTrue(model.list.isSearch, name)
            await model.clearSearch()
            XCTAssertFalse(model.list.isSearch, name)
            XCTAssertEqual(model.sidebar.selection, starts ? .smart(.allInboxes) : .mailbox(id: 10), name)
        }
    }

    /// A query is typed and message 2 is picked before the search runs: the
    /// pick stays in front, with the results behind it. A query typed after
    /// the pick brings the results in front.
    func testTheLaterOfASearchAndAPickIsInFront() async throws {
        for (typesFirst, searchRunsFirst) in [(true, false), (true, true), (false, false), (false, true)] {
            let name: String = "types first: \(typesFirst), the search runs first: \(searchRunsFirst)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox(searchDebounce: .milliseconds(120))
            await pick(9, in: model)
            if typesFirst {
                model.updateSearch("tomorrow")
            }
            let held: HeldCall = HeldCall()
            service.messageRowHook = { held.wait() }
            let picked: Task<Void, Never> = Task { @MainActor in await self.pick(2, in: model) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.messageRowHook = nil
            if !typesFirst {
                model.updateSearch("tomorrow")
            }
            if searchRunsFirst {
                await model.searchTask?.value
            }
            held.release()
            await picked.value
            await model.searchTask?.value

            XCTAssertEqual(model.searchText, "tomorrow", name)
            XCTAssertTrue(model.list.isSearch, name)
            XCTAssertEqual(model.tabs.active?.threadID, typesFirst ? 100 : nil, name)
            if typesFirst, model.tabs.active != nil {
                try await assertReplyGoes(to: 2, from: model, service, name)
            }
        }
    }

    /// Message 5 is taken out of the Inbox while it is also in the folder
    /// Project, or is moved there, and Project is shown and message 5
    /// opened there before the command ends or after it. It belongs there,
    /// so it stays in the list and open.
    func testACommandThatEndsLateLeavesTheRowInAnotherFolder() async throws {
        for (isMove, inBulk, commandEndsFirst) in [
            (false, false, false), (false, false, true), (false, true, false), (false, true, true),
            (true, true, false), (true, true, true),
        ] {
            let name: String = "moved there: \(isMove), in bulk: \(inBulk), the command ends first: \(commandEndsFirst)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            service.addMailbox(id: 40, accountID: 1, name: "Project", kind: .folder)
            service.addMessages([6], to: 40, read: true)
            service.setThread([6], threadId: 600)
            if !isMove {
                service.addCopy(of: 5, in: 40)
            }
            await model.sidebar.load()
            await model.selectMailbox(10)
            await model.open(5)
            let row: MessageRow = try XCTUnwrap(model.list.selectedRow, name)
            let held: HeldCall = HeldCall()
            hold(isMove ? .move : .archive, with: held, in: service)
            let given: Task<Void, Never> = Task { @MainActor in
                if isMove {
                    await model.runBulk(.move(folder: "Project"), on: [row], destination: 40)
                } else if inBulk {
                    await model.runBulk(.archive, on: [row])
                } else {
                    await model.perform(.archive)
                }
            }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            if commandEndsFirst {
                held.release()
                await given.value
            }
            await model.selectMailbox(40)
            await model.open(5)
            held.release()
            await given.value

            XCTAssertEqual(Set(model.list.rows.map(\.id)), [5, 6], name)
            XCTAssertEqual(model.list.selectedID, 5, name)
            XCTAssertEqual(model.reader.replyTargetID, 5, name)
            if model.reader.replyTargetID == 5 {
                try await assertReplyGoes(to: 5, from: model, service, name)
            }
        }
    }

    /// The row menu of message 5, open in the mailbox tab, is open when
    /// message 2, or message 5 itself, is picked in Spotlight. What is
    /// chosen in the menu then is done to message 5, and the tab of the
    /// pick stays in front.
    func testAnOpenRowMenuActsOnItsOwnRow() async throws {
        for (item, picked) in [RowMenuItem.archive, .trash, .spam, .snooze, .move].flatMap({ [($0, UInt64(2)), ($0, UInt64(5))] }) {
            let name: String = "\(item), \(picked) picked"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            await model.open(5)
            model.openRowMenu(.conversation(5), at: .zero)
            await pick(picked, in: model)
            await model.chooseRowMenu(item)
            await model.chooseSnooze(until: Date(timeIntervalSinceNow: 86_400))
            await model.choose(.destination(MoveDestination(mailboxID: 30, title: "Archive", icon: .folder)))

            XCTAssertEqual(Set(model.list.rows.map(\.id)), [2, 9], name)
            XCTAssertEqual(model.tabs.active?.threadID, picked == 2 ? 100 : 500, name)
            XCTAssertEqual(model.activeReader.replyTargetID, picked, name)
            if picked == 2, model.activeReader.replyTargetID == 2 {
                try await assertReplyGoes(to: 2, from: model, service, name)
            }
        }
    }

    /// The command palette, titled with the subject of message 5, is open
    /// when message 2 is picked in Spotlight or in a notification: it
    /// closes, so nothing chosen in it reaches another message.
    func testThePaletteClosesWhenAnotherMessageComesInFront() async throws {
        for (opening, isOpen) in [("new tab", false), ("open tab", true), ("notification", false)] {
            let (_, model): (FakeMailService, AppModel) = await makeInbox()
            if isOpen {
                await pick(2, in: model)
            }
            await pick(5, in: model)
            await model.perform(.openCommandPalette)
            XCTAssertTrue(model.palette.isOpen, opening)
            if opening == "notification" {
                await model.handleNotification(.open, target: NotificationTarget(messageID: 2, threadID: 100, mailboxID: 10, accountID: 1))
            } else {
                await pick(2, in: model)
            }

            XCTAssertFalse(model.palette.isOpen, opening)
            XCTAssertEqual(model.activeReader.replyTargetID, 2, opening)
        }
    }

    /// Archive is chosen in the palette for message 5, and the pick of
    /// message 2, looked up since before, comes in front before the
    /// command's task begins or after it has ended. Message 5 is archived.
    func testAPaletteCommandActsOnWhatWasInFrontWhenItWasChosen() async throws {
        for (command, commandEndsFirst) in [MailCommand.archive, .trash, .closeTab].flatMap({ [($0, false), ($0, true)] }) {
            let name: String = "\(command), the command ends first: \(commandEndsFirst)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            await pick(2, in: model)
            await pick(5, in: model)
            await model.perform(.openCommandPalette)
            let entry: PaletteEntry = try XCTUnwrap(model.palette.entries.first { $0.action == .command(command) }, name)
            let started: Task<Void, Never> = model.startPaletteEntry(entry)
            if commandEndsFirst {
                await started.value
                await pick(2, in: model)
            } else {
                // What the pick does once its message is found, in one go.
                model.palette.close()
                model.tabs.activate(try XCTUnwrap(model.tabs.tab(forThread: 100), name))
                await started.value
            }

            XCTAssertEqual(Set(model.list.rows.map(\.id)), command == .closeTab ? [2, 5, 9] : [2, 9], name)
            XCTAssertEqual(model.tabs.tabs.map(\.threadID), [100], name)
            XCTAssertEqual(model.activeReader.replyTargetID, 2, name)
            if model.activeReader.replyTargetID == 2 {
                try await assertReplyGoes(to: 2, from: model, service, name)
            }
        }
    }

    /// Message 5 is open in a tab in front of the Outbox, or of the Inbox:
    /// Reply answers it and Move to Trash takes it away, and the message
    /// selected in the Outbox stays queued as it is.
    func testACommandInATabLeavesTheOutboxBehindItAlone() async throws {
        for (command, overOutbox) in [MailCommand.reply, .trash, .archive].flatMap({ [($0, true), ($0, false)] }) {
            let name: String = "\(command), the Outbox behind: \(overOutbox)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            service.addOutboxEntry(id: 30, accountID: 1, subject: "Waiting", to: [Person(name: "Ben", email: "ben@example.com")])
            await model.outbox.refresh()
            let queued: [OutboxEntry] = model.outbox.entries
            if overOutbox {
                await model.select(.outbox)
                model.outbox.select(30)
            }
            await pick(5, in: model)
            await model.start(command).value

            XCTAssertEqual(queued.map(\.id), [30], name)
            XCTAssertEqual(try service.waitingOutbox(), queued, name)
            XCTAssertEqual(try service.drafts().count, 0, name)
            if command == .reply {
                XCTAssertEqual(model.activeReader.quickReply?.isOpen, true, name)
                try await assertReplyGoes(to: 5, from: model, service, name)
            } else {
                XCTAssertEqual(model.tabs.tabs.map(\.threadID), [], name)
                await model.selectMailbox(10)
                XCTAssertEqual(Set(model.list.rows.map(\.id)), [2, 9], name)
            }
        }
    }

    /// The row menu's read and star changes are made to its own row too.
    func testAnOpenRowMenuMarksItsOwnRow() async throws {
        for item in [RowMenuItem.markUnread, .star] {
            let name: String = "\(item)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            await model.open(5)
            model.openRowMenu(.conversation(5), at: .zero)
            await pick(2, in: model)
            await model.chooseRowMenu(item)

            XCTAssertEqual(service.message(5)?.isRead, item != .markUnread, name)
            XCTAssertEqual(service.message(5)?.isStarred, item == .star, name)
            XCTAssertEqual(service.message(2)?.isRead, true, name)
            XCTAssertEqual(service.message(2)?.isStarred, false, name)
            XCTAssertEqual(model.activeReader.state.row?.id, 2, name)
        }
    }

    /// Message 2 is open in tab 2, and message 5 in tab 3 in front or in
    /// the mailbox tab. A command is given by a key, and tab 2 chosen
    /// before its task begins or after it has ended: it is done to message
    /// 5, and message 2 stays as it is and is answered.
    func testACommandActsOnWhatWasInFrontWhenItWasGiven() async throws {
        let commands: [MailCommand] = [.archive, .trash, .spam, .snooze, .move, .toggleStar, .markUnread, .toggleRead, .closeTab]
        for (command, inTab) in commands.flatMap({ [($0, true), ($0, false)] }) where inTab || command != .closeTab {
            for commandEndsFirst in [false, true] {
                let name: String = "\(command), in a tab: \(inTab), the command ends first: \(commandEndsFirst)"
                let (service, model): (FakeMailService, AppModel) = await makeInbox()
                await pick(2, in: model)
                if inTab {
                    await pick(5, in: model)
                } else {
                    model.tabs.selectMailbox()
                    await model.open(5)
                }
                let started: Task<Void, Never> = model.start(command)
                if commandEndsFirst {
                    await started.value
                }
                XCTAssertTrue(model.handleTabKey(.select(2)), name)
                await started.value
                await model.chooseSnooze(until: Date(timeIntervalSinceNow: 86_400))
                await model.choose(.destination(MoveDestination(mailboxID: 30, title: "Archive", icon: .folder)))

                switch command {
                case .toggleStar:
                    XCTAssertEqual(service.message(5)?.isStarred, true, name)
                case .markUnread, .toggleRead:
                    XCTAssertEqual(service.message(5)?.isRead, false, name)
                case .closeTab:
                    XCTAssertEqual(model.tabs.tabs.map(\.threadID), [100], name)
                default:
                    XCTAssertEqual(Set(model.list.rows.map(\.id)), [2, 9], name)
                    XCTAssertEqual(model.tabs.tabs.map(\.threadID), [100], name)
                }
                XCTAssertEqual(service.message(2)?.isStarred, false, name)
                XCTAssertEqual(service.message(2)?.isRead, true, name)
                XCTAssertEqual(model.activeReader.state.row?.id, 2, name)
                if model.activeReader.state.row?.id == 2 {
                    try await assertReplyGoes(to: 2, from: model, service, name)
                }
            }
        }
    }

    /// Two rows are selected and Archive is given; another tab is chosen
    /// before its task begins. The selected rows are archived.
    func testABulkCommandActsOnWhatWasSelectedWhenItWasGiven() async throws {
        let (_, model): (FakeMailService, AppModel) = await makeInbox()
        await pick(2, in: model)
        model.tabs.selectMailbox()
        await model.open(5)
        await model.toggleSelection(9)
        XCTAssertEqual(model.bulkTargets?.count, 2)
        let started: Task<Void, Never> = model.start(.archive)
        XCTAssertTrue(model.handleTabKey(.select(2)))
        await started.value

        XCTAssertEqual(model.list.rows.map(\.id), [2])
        XCTAssertEqual(model.tabs.active?.threadID, 100)
    }

    /// While message 5 in tab 3 is taken away, tab 2 is chosen and then tab
    /// 3 again, by its number, in the menu or in Spotlight: it stays then.
    /// When the user stays in tab 2, or never leaves tab 3, it closes.
    func testATabChosenAgainWhileItsCommandRunsStays() async throws {
        for (command, back) in Command.allCases.flatMap({ command in
            ["number", "menu", "Spotlight", "stays away", "never leaves"].map { (command, $0) }
        }) {
            let name: String = "\(command), \(back)"
            let (service, model): (FakeMailService, AppModel) = await makeInbox()
            await pick(2, in: model)
            await pick(5, in: model)
            let held: HeldCall = HeldCall()
            hold(command, with: held, in: service)
            let given: Task<Void, Error> = Task { @MainActor in try await self.give(command, in: model) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            if back != "never leaves" {
                XCTAssertTrue(model.handleTabKey(.select(2)), name)
            }
            switch back {
            case "number":
                XCTAssertTrue(model.handleTabKey(.select(3)), name)
            case "menu":
                model.tabs.openMenu()
                model.tabs.chooseMenuRow(2)
            case "Spotlight":
                await pick(5, in: model)
            default:
                break
            }
            held.release()
            try await given.value

            let stays: Bool = !["stays away", "never leaves"].contains(back)
            XCTAssertEqual(model.tabs.tabs.map(\.threadID), stays ? [100, 500] : [100], name)
            XCTAssertEqual(model.activeReader.replyTargetID, stays ? 5 : 2, name)
            if model.activeReader.replyTargetID == (stays ? 5 : 2) {
                try await assertReplyGoes(to: stays ? 5 : 2, from: model, service, name)
            }
        }
    }
}
