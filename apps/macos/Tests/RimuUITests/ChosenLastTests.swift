import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// What the user chose last counts from the moment they chose it: a click
/// stays where it was made, however late what was asked for before it begins or ends.
@MainActor
final class ChosenLastTests: XCTestCase {
    /// Undo of a move waits for an Archive; a row clicked meanwhile keeps the cursor.
    func testAClickWhileUndoWaitsKeepsTheCursor() async throws {
        for isFromBar in [true, false] {
            for isDeletion in [true, false] {
                let name: String = "bar: \(isFromBar), deletion for good: \(isDeletion)"
                let (service, model) = await CommandOrderFixtures.makeApp()
                service.addMessages([1, 2], to: 10, read: true)
                await model.refreshLive()
                if isDeletion {
                    let plan: DeletionPlanInfo = try service.planDeleteMessages(
                        messages: [ListedMessage(mailboxId: 10, messageId: 7)])
                    let batch: BatchInfo = try service.deleteForGood(plan: plan, undoSeconds: 60)
                    await model.refreshLive()
                    model.undo.present(
                        UndoOffer(
                            kind: .deletedForGood(batchID: try XCTUnwrap(batch.id), messageID: 7, accountIDs: [1]),
                            label: "Deleted", accountID: 1), lifetime: .seconds(60))
                } else {
                    await model.start(.archive).value
                }
                XCTAssertFalse(service.ids(in: 10).contains(7), name)
                await model.open(8)
                let hold: HeldCall = HeldCall()
                service.archiveThreadHook = { hold.wait() }
                var tasks: [Task<Void, Never>] = [model.start(.archive)]
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                tasks.append(isFromBar ? model.startUndoFromBar() : model.start(.undo))
                tasks.append(model.startClick(9, .activate))
                hold.release()
                for task in tasks {
                    await task.value
                }
                XCTAssertEqual(model.list.selectedID, 9, name)
                XCTAssertEqual(model.reader.state.row?.id, 9, name)
                await model.start(.trash).value
                XCTAssertFalse(service.ids(in: 10).contains(9), name)
                XCTAssertEqual(service.ids(in: 10).contains(7), isFromBar, name)
            }
        }
    }

    /// Rows added to the selection while Undo runs: the cursor stays under them.
    func testASelectionMadeWhileUndoRunsKeepsTheCursor() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.start(.archive).value
        let hold: HeldCall = HeldCall()
        service.undoAllHook = { hold.wait() }
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let click: Task<Void, Never> = model.startClick(9, .toggleSelection)
        hold.release()
        await undoing.value
        await click.value
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        XCTAssertEqual(model.list.selectedID, 8)
        XCTAssertEqual(model.list.multi.ids, [8, 9])
    }

    /// A mailbox chosen before Undo is no later choice: Undo opens its row there.
    func testUndoAfterAMailboxWasChosenOpensItsRow() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.start(.archive).value
        await model.selectMailbox(12)
        service.listHold.holdNext()
        let choosing: Task<Void, Never> = model.startSelecting(.mailbox(id: 10))
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try await QuickReplyFixtures.waitUntil { service.listHold.isHolding }
        service.listHold.release()
        await choosing.value
        await undoing.value
        XCTAssertEqual(model.list.selectedID, 7)
        XCTAssertEqual(model.reader.state.row?.id, 7)
    }

    /// Commands about what is open take it with the key: a row clicked, or a
    /// tab chosen, before their task begins changes nothing.
    func testCommandsAreAboutWhatWasOpen() async throws {
        for isTab in [false, true] {
            for command in [
                MailCommand.print, .printConversation, .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .saveAllAttachments, .showHeaders, .showRawMessage,
                .findInMessage,
            ] {
                let name: String = "\(command), tab: \(isTab)"
                let desk: RecordingDesk = RecordingDesk()
                let (service, model) = await CommandOrderFixtures.makeApp(desk: desk)
                service.setDetails(
                    MessageDetailsInfo(
                        from: [Person(name: "Anna", email: "anna@example.com")], to: [], cc: [], subject: "Subject 7",
                        attachments: ["a.txt", "b.txt"].map { AttachmentInfo(filename: $0, mime: "text/plain", size: 1) },
                        mailboxId: 10),
                    for: 7)
                if isTab {
                    await model.openInNewTab(9)
                    model.tabs.selectMailbox()
                }
                await model.open(8)
                await model.open(7)
                let task: Task<Void, Never> = model.start(command)
                var click: Task<Void, Never>?
                if isTab {
                    model.tabs.activate(try XCTUnwrap(model.tabs.tabs.first))
                } else {
                    click = model.startClick(9, .activate)
                }
                await task.value
                await click?.value
                switch command {
                case .print, .printConversation:
                    XCTAssertEqual(desk.printed, [[7]], name)
                case .copyMessageMarkdown, .copyConversationMarkdown:
                    XCTAssertEqual(service.copiedMarkdownStore.calls.map(\.scope), [.message(messageId: 7)], name)
                case .saveMessage:
                    XCTAssertEqual(desk.saved.count, 1, name)
                    XCTAssertEqual(desk.saved.first?.contains("7"), true, "\(desk.saved) \(name)")
                case .saveAllAttachments:
                    XCTAssertEqual(desk.folders, 1, name)
                case .showHeaders, .showRawMessage:
                    XCTAssertEqual(model.sources.windows.map(\.messageID), [7], name)
                default:
                    XCTAssertEqual(model.reader.find.isOpen, isTab, "closed again by the click: \(name)")
                    XCTAssertEqual(model.tabs.active?.reader.find.isOpen ?? false, false, name)
                }
            }
        }
    }

    /// `o`, and a click on a draft, with a row clicked right after.
    func testAClickRightAfterOpeningARowStays() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        service.addMailbox(id: 13, accountID: 1, name: "Drafts", kind: .drafts)
        service.addMessages([41, 42], to: 13, read: true)
        await model.refreshLive()
        for command in [true, false] {
            for (mailbox, first, second) in [(Int64(10), UInt64(8), UInt64(9)), (13, 41, 42)] {
                let name: String = "o: \(command), in \(mailbox)"
                await model.selectMailbox(mailbox)
                model.list.select(first)
                let tasks: [Task<Void, Never>] = [
                    command ? model.start(.openConversation) : model.startClick(first, .activate),
                    model.startClick(second, .activate),
                ]
                XCTAssertEqual(model.list.selectedID, second, name)
                for task in tasks {
                    await task.value
                }
                XCTAssertEqual(model.list.selectedID, second, name)
                XCTAssertEqual(model.reader.state.row?.id, second, name)
            }
        }
    }

    /// A tab chosen right after a command that shows the mailbox tab, or
    /// another tab, stays in front.
    func testATabChosenLastStaysInFront() async throws {
        let begin: [(String, @MainActor (AppModel) -> Task<Void, Never>)] = [
            ("g i", { $0.start(.goToInbox) }),
            ("sidebar", { $0.startSelecting(.mailbox(id: 11)) }),
            ("new tab", { $0.start(.openInNewTab) }),
            ("click", { $0.startClick(8, .openInTab) }),
            ("tab there already", { $0.startClick(9, .openInTab) }),
            ("filter", { $0.start(.filterUnread) }),
        ]
        for (name, command) in begin {
            let (_, model) = await CommandOrderFixtures.makeApp()
            await model.openInNewTab(21)
            await model.openInNewTab(9)
            await model.openInNewTab(8)
            model.tabs.close(try XCTUnwrap(model.tabs.active))
            model.tabs.selectMailbox()
            await model.open(7)
            let chosen: MailTab = try XCTUnwrap(model.tabs.tabs.last)
            let task: Task<Void, Never> = command(model)
            if name == "tab there already" {
                model.tabs.selectMailbox()
            } else {
                model.tabs.activate(chosen)
            }
            await task.value
            XCTAssertTrue(name == "tab there already" ? model.tabs.active == nil : model.tabs.active === chosen, name)
            XCTAssertNil(model.commandOrder.running, name)
        }
    }

    /// A conversation is on its way to a tab, new or there already, when a
    /// row is clicked: the tab stays behind the list, and Delete is about the row.
    func testARowClickedWhileATabOpensIsWhatDeleteIsAbout() async throws {
        let open: [(String, @MainActor (AppModel) -> Task<Void, Never>)] = [
            ("click", { $0.startClick(8, .openInTab) }),
            (
                "menu",
                {
                    $0.openRowMenu(.conversation(8), at: .zero)
                    return $0.startRowMenu($0.rowMenuPress(.openInNewTab))
                }
            ),
        ]
        for (name, command) in open {
            for isThere in [false, true] {
                for click in [RowClick.Action.activate, .toggleSelection] {
                    let label: String = "\(name), there: \(isThere), \(click)"
                    let (service, model) = await CommandOrderFixtures.makeApp()
                    if isThere {
                        await model.openInNewTab(8)
                        model.tabs.selectMailbox()
                    }
                    let tasks: [Task<Void, Never>] = [command(model), model.startClick(9, click), model.start(.trash)]
                    for task in tasks {
                        await task.value
                    }
                    XCTAssertEqual(service.ids(in: 10), click == .activate ? [7, 8] : [8], label)
                    XCTAssertNil(model.tabs.active, label)
                    XCTAssertEqual(model.tabs.tabs.map(\.reader.state.row?.id), [8], label)
                }
            }
        }
    }

    /// The end of a selection moves while Undo runs, with the same rows
    /// selected: the cursor and the conversation behind the selection stay.
    func testACursorMovedInTheSelectionWhileUndoRunsStays() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.start(.archive).value
        await model.startClick(9, .selectRange).value
        let hold: HeldCall = HeldCall()
        service.undoAllHook = { hold.wait() }
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let tasks: [Task<Void, Never>] = [
            undoing, model.startClick(9, .selectRange), model.start(.extendSelectionDown),
        ]
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        XCTAssertEqual(model.list.multi.ids, [8, 9])
        XCTAssertEqual(model.list.selectedID, 9)
        XCTAssertEqual(model.reader.state.row?.id, 8)
        await model.start(.clearSearch).value
        XCTAssertEqual(model.list.selectedID, 8)
        await model.start(.trash).value
        XCTAssertEqual(service.ids(in: 10), [7, 9])
    }

    /// A tab chosen while Undo runs is no choice in the list behind it: the
    /// cursor is on what came back, and the tab stays in front.
    func testATabChosenWhileUndoRunsStaysAndTheListFollows() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.openInNewTab(9)
        model.tabs.selectMailbox()
        await model.start(.archive).value
        let hold: HeldCall = HeldCall()
        service.undoAllHook = { hold.wait() }
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        model.tabs.activate(try XCTUnwrap(model.tabs.tabs.first))
        hold.release()
        await undoing.value
        XCTAssertEqual(model.tabs.active?.reader.state.row?.id, 9)
        XCTAssertEqual(model.list.selectedID, 7)
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }
}
