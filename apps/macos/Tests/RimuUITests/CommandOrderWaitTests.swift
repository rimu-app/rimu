import Foundation
import Observation
import RimuCore
import XCTest

@testable import RimuUI

/// Holds the first of several calls until it is released; the later ones go through.
private final class FirstCallHold: @unchecked Sendable {
    /// Guards the state.
    private let lock: NSLock = NSLock()
    /// Whether a call came.
    private var came: Bool = false
    /// Where the first one waits.
    private let held: HeldCall = HeldCall()

    /// Whether the first call waits.
    var isWaiting: Bool {
        held.isWaiting
    }

    /// Let the first call go on.
    func release() {
        held.release()
    }

    /// Block the first call; not for the main thread.
    func pass() {
        let isFirst: Bool = lock.withLock {
            defer { came = true }
            return !came
        }
        if isFirst {
            held.wait()
        }
    }
}

/// Commands given while an earlier one still changes what they are to act
/// on: they wait and act on what it leads to, in the order given, or on nothing.
@MainActor
final class CommandOrderWaitTests: XCTestCase {
    /// Work's Inbox (10) with some conversations, its Archive (11) with 21
    /// and 22 and its Trash (12) with 31 and 32; Personal's Inbox (20) with
    /// 41 and its Archive (21) with 51 and 52. One conversation is open.
    ///
    /// - Parameters:
    ///   - inbox: Work's Inbox.
    ///   - pageSize: How many rows the list reads at once.
    ///   - mailbox: The mailbox shown.
    ///   - opened: The row to open; `nil` for none.
    /// - Returns: The fake and the model.
    private func makeApp(
        inbox: [UInt64] = [1, 2, 3, 4, 5], pageSize: UInt32 = 50, showing mailbox: Int64 = 10, opened: UInt64? = 1
    ) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMailbox(id: 12, accountID: 1, name: "Trash", kind: .trash)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Archive", kind: .archive)
        service.addMessages(inbox, to: 10, read: true)
        service.addMessages([21, 22], to: 11, read: true)
        service.addMessages([31, 32], to: 12, read: true)
        service.addMessages([41], to: 20, read: true)
        service.addMessages([51, 52], to: 21, read: true)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory, writer: { _, _, _ in }, remover: { _, _ in },
                keychain: { _, _ in "pw" }),
            pageSize: pageSize, searchDebounce: .zero, undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}))
        await model.loadInitialState()
        await model.selectMailbox(mailbox)
        if let opened {
            await model.open(opened)
        }
        return (service, model)
    }

    /// Give commands one after the other, as keys do, and wait for all.
    ///
    /// - Parameters:
    ///   - commands: The commands.
    ///   - yields: Whether the tasks get a turn in between.
    ///   - model: The app.
    private func give(_ commands: [MailCommand], yields: Bool = false, to model: AppModel) async {
        var tasks: [Task<Void, Never>] = []
        for command in commands {
            tasks.append(model.start(command))
            if yields {
                await Task.yield()
            }
        }
        for task in tasks {
            await task.value
        }
    }

    /// How often the fake was asked for something.
    ///
    /// - Parameters:
    ///   - call: The call's name.
    ///   - service: The fake.
    /// - Returns: The count.
    private func count(_ call: String, _ service: FakeMailService) -> Int {
        service.calls.filter { $0 == call }.count
    }

    /// Hold the first Archive.
    ///
    /// - Parameter service: The fake.
    /// - Returns: Where it waits.
    private func holdArchive(_ service: FakeMailService) -> FirstCallHold {
        let hold: FirstCallHold = FirstCallHold()
        service.archiveThreadHook = { hold.pass() }
        return hold
    }

    // MARK: Moves

    /// `e`, `!` or `#` three times on five conversations takes three, and
    /// Undo brings back those three, one at a time.
    func testThreeMovesTakeThreeRows() async {
        for (command, call) in [(MailCommand.archive, "archiveThread"), (.trash, "trashThread")] {
            for yields in [false, true] {
                let (service, model) = await makeApp()
                await give([command, command, command], yields: yields, to: model)
                let name: String = "\(command), yields: \(yields)"
                XCTAssertEqual(service.ids(in: 10), [4, 5], name)
                XCTAssertEqual(count(call, service), 3, name)
                XCTAssertEqual(model.list.selectedID, 4, name)
                XCTAssertEqual(model.reader.state.row?.id, 4, name)
                XCTAssertEqual(model.undo.history.entries.count, 3, name)
                for left in [[3, 4, 5], [2, 3, 4, 5], [UInt64](1...5)] {
                    await model.start(.undo).value
                    XCTAssertEqual(service.ids(in: 10), left, name)
                }
                await model.start(.undo).value
                XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5], "nothing else to take back: \(name)")
            }
        }
    }

    /// A slow first Archive: nothing is moved twice, and what waits follows in the order given.
    func testADelayedFirstMove() async throws {
        let (service, model) = await makeApp()
        let hold: FirstCallHold = holdArchive(service)
        var tasks: [Task<Void, Never>] = [model.start(.archive)]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        tasks += [model.start(.next), model.start(.archive), model.start(.toggleStar)]
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(count("archiveThread", service), 0)
        XCTAssertEqual(model.undo.history.entries.count, 0)
        XCTAssertEqual(model.list.selectedID, 1, "the cursor waits too")
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [2, 4, 5], "1, then from 2 to 3, and that")
        XCTAssertEqual(service.message(4)?.isStarred, true)
        XCTAssertEqual(service.message(1)?.isStarred, false)
        XCTAssertEqual(model.undo.history.entries.count, 3)
    }

    /// A first Archive that is refused: what waited does nothing, the
    /// history has only what happened, and the next key works again.
    func testARefusedFirstMove() async throws {
        for held in [false, true] {
            let (service, model) = await makeApp()
            await model.start(.toggleStar).value
            let hold: FirstCallHold = holdArchive(service)
            if !held {
                hold.release()
            }
            service.failActions(with: CocoaError(.fileWriteNoPermission))
            var tasks: [Task<Void, Never>] = [model.start(.archive)]
            tasks += [MailCommand.next, .trash, .archive, .undo].map { model.start($0) }
            if held {
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                hold.release()
            }
            for task in tasks {
                await task.value
            }
            service.failActions(with: nil)
            XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5], "held: \(held)")
            XCTAssertEqual(count("trashThread", service), 0)
            XCTAssertEqual(count("archiveThread", service), 1)
            XCTAssertEqual(model.list.selectedID, 1)
            XCTAssertEqual(model.undo.history.entries.count, 1, "the star")
            XCTAssertEqual(service.message(1)?.isStarred, true, "Undo did not take back something older")
            XCTAssertEqual(model.notice?.hasPrefix("Archive failed"), true)
            await give([.archive, .archive], to: model)
            XCTAssertEqual(service.ids(in: 10), [3, 4, 5])
        }
    }

    /// `e` and at once Undo takes back that Archive, not something older.
    func testUndoRightAfterAMove() async throws {
        let (service, model) = await makeApp()
        await model.start(.archive).value
        let hold: FirstCallHold = holdArchive(service)
        let moving: Task<Void, Never> = model.start(.archive)
        let undoing: Task<Void, Never> = model.start(.undo)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        hold.release()
        await moving.value
        await undoing.value
        XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5])
        XCTAssertEqual(model.undo.history.entries.count, 1)
    }

    /// Archive over a selection and at once Archive again: the second takes the row the cursor came to.
    func testABulkMoveAndAnother() async {
        for yields in [false, true] {
            let (service, model) = await makeApp()
            await model.perform(.extendSelectionDown)
            await give([.archive, .archive], yields: yields, to: model)
            XCTAssertEqual(service.ids(in: 10), [4, 5], "yields: \(yields)")
            XCTAssertEqual(count("archiveThread", service), 3)
            XCTAssertEqual(model.undo.history.entries.count, 2)
        }
    }

    /// What does not depend on the target does not wait for a slow Archive.
    func testWhatDoesNotWait() async throws {
        let (service, model) = await makeApp()
        let hold: FirstCallHold = holdArchive(service)
        let moving: Task<Void, Never> = model.start(.archive)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let waiting: Task<Void, Never> = model.start(.archive)
        await model.start(.compose).value
        XCTAssertEqual(model.compose.models.count, 1)
        CommandOrderFixtures.returnFromWindows(in: model)
        let searches: Int = model.searchFocusToken
        await model.start(.focusSearch).value
        XCTAssertEqual(model.searchFocusToken, searches + 1)
        await model.start(.openCommandPalette).value
        XCTAssertTrue(model.palette.isOpen)
        await model.start(.sync).value
        XCTAssertEqual(service.ids(in: 10).count, 5, "all that while the first one runs")
        hold.release()
        await moving.value
        await waiting.value
        XCTAssertEqual(service.ids(in: 10), [3, 4, 5])
    }

    // MARK: Undo

    /// Undo and at once Delete takes the conversation that came back, as
    /// it does when Undo is waited for: with `z` and with the bar's button,
    /// however long it takes.
    func testUndoAndDelete() async throws {
        for isButton in [false, true] {
            for isHeld in [false, true] {
                let (service, model) = await makeApp(inbox: [7, 8, 9], opened: 7)
                await model.start(.archive).value
                let hold: FirstCallHold = FirstCallHold()
                if isHeld {
                    service.undoAllHook = { hold.pass() }
                }
                var tasks: [Task<Void, Never>] = [isButton ? model.startUndoFromBar() : model.start(.undo)]
                tasks.append(model.start(.trash))
                if isHeld {
                    try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                    tasks += [model.start(.next), model.start(.toggleStar)]
                    XCTAssertEqual(count("trashThread", service), 0)
                    hold.release()
                }
                for task in tasks {
                    await task.value
                }
                let name: String = "button: \(isButton), held: \(isHeld)"
                XCTAssertEqual(service.ids(in: 10), [8, 9], name)
                XCTAssertEqual(count("trashThread", service), 1, name)
                XCTAssertEqual(service.message(9)?.isStarred, isHeld, name)
                XCTAssertEqual(service.message(8)?.isStarred, false, name)
                XCTAssertNil(model.commandOrder.running, name)
            }
        }
    }

    /// Undo that fails, or comes too late, brings nothing back: Delete after it takes nothing else.
    func testAnUndoThatFails() async throws {
        for isLate in [false, true] {
            for isButton in [false, true] {
                let (service, model) = await makeApp(inbox: [7, 8, 9], opened: 7)
                await model.start(.archive).value
                if isLate {
                    guard case .move(.group(let ids), _) = try XCTUnwrap(model.undo.newest).kind else {
                        return XCTFail("a conversation was moved")
                    }
                    ids.forEach(service.forgetUndo(of:))
                } else {
                    service.failUndo(CocoaError(.fileWriteNoPermission))
                }
                let undoing: Task<Void, Never> = isButton ? model.startUndoFromBar() : model.start(.undo)
                await give([.trash, .undo], to: model)
                await undoing.value
                let name: String = "late: \(isLate), button: \(isButton)"
                XCTAssertEqual(service.ids(in: 10), [8, 9], name)
                XCTAssertEqual(count("trashThread", service), 0, name)
                XCTAssertNotNil(model.notice, name)
                service.failUndo(nil)
                await model.start(.trash).value
                XCTAssertEqual(service.ids(in: 10), [9], "the next key works again: \(name)")
            }
        }
    }

    /// A row clicked while Undo runs is what the next command is about, at once.
    func testAClickDuringUndo() async throws {
        let (service, model) = await makeApp(inbox: [7, 8, 9], opened: 7)
        await model.start(.archive).value
        let hold: FirstCallHold = FirstCallHold()
        service.undoAllHook = { hold.pass() }
        var tasks: [Task<Void, Never>] = [model.start(.undo), model.start(.trash)]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        tasks.append(model.startClick(9, .activate))
        await model.start(.trash).value
        XCTAssertEqual(service.ids(in: 10), [8], "before Undo is over")
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [7, 8])
        XCTAssertEqual(count("trashThread", service), 1)
    }

    /// The bar's button while a second Archive runs takes back the first,
    /// which the bar showed, and Delete after it takes that one.
    func testTheUndoButtonDuringAnotherMove() async throws {
        let (service, model) = await makeApp(inbox: [7, 8, 9], opened: 7)
        await model.start(.archive).value
        let hold: FirstCallHold = holdArchive(service)
        var tasks: [Task<Void, Never>] = [model.start(.archive)]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        tasks += [model.startUndoFromBar(), model.start(.trash)]
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [9])
        XCTAssertEqual(count("trashThread", service), 1)
        XCTAssertEqual(model.undo.newest?.messageID, 7)
    }

    /// Undo in a message window moves the main window's cursor: a command there waits for it.
    func testUndoInAMessageWindow() async throws {
        let (service, model) = await makeApp(inbox: [7, 8, 9], opened: 7)
        await model.openInWindow(9)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        await model.start(.archive).value
        XCTAssertEqual(service.ids(in: 10), [8, 9])
        model.messageWindows.focus(window.id)
        let undoing: Task<Void, Never> = model.start(.undo)
        model.messageWindows.blur(window.id)
        await model.start(.trash).value
        await undoing.value
        XCTAssertEqual(service.ids(in: 10), [8, 9])
        XCTAssertEqual(count("trashThread", service), 1)
        XCTAssertNil(window.commandOrder.running)
        XCTAssertNil(model.commandOrder.running)
    }

    // MARK: Stars and read marks

    /// `s` twice stars and takes it back, and so with `u`; `s` and Undo take
    /// back the star, not something older. `j` waits for neither.
    func testAStarAndWhatFollows() async {
        let (service, model) = await makeApp()
        await give([.toggleStar, .toggleStar], to: model)
        XCTAssertEqual(service.message(1)?.isStarred, false)
        await give([.toggleRead, .toggleRead], to: model)
        XCTAssertEqual(service.message(1)?.isRead, true)
        await model.start(.archive).value
        await give([.toggleStar, .undo], to: model)
        XCTAssertEqual(service.message(2)?.isStarred, false)
        XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5], "the Archive stands")
        let starring: Task<Void, Never> = model.start(.toggleStar)
        let moving: Task<Void, Never> = model.start(.next)
        XCTAssertEqual(model.list.selectedID, 3)
        await starring.value
        await moving.value
        XCTAssertEqual(service.message(2)?.isStarred, true)
    }

    // MARK: Rows still to be read

    /// `j` past the last row read goes on to the next one, which the command
    /// after it takes. It takes nothing when that cannot be read, and the
    /// row clicked when one is meanwhile.
    func testAStepToARowStillToBeRead() async throws {
        for command in [MailCommand.next, .extendSelectionDown] {
            for ending in ["read", "failed", "clicked"] {
                let (service, model) = await makeApp(inbox: [1, 2, 3, 4, 5], pageSize: 2)
                let last: UInt64 = try XCTUnwrap(model.list.rows.last?.id)
                XCTAssertFalse(model.list.reachedEnd)
                model.list.select(last)
                var tasks: [Task<Void, Never>] = []
                switch ending {
                case "read":
                    tasks = [model.start(command), model.start(.archive)]
                case "failed":
                    service.failList(with: CocoaError(.fileReadUnknown))
                    tasks = [model.start(command), model.start(.archive)]
                default:
                    service.listHold.holdNext()
                    tasks = [model.start(command)]
                    try await QuickReplyFixtures.waitUntil { service.listHold.isHolding }
                    tasks += [model.start(.trash), model.startClick(1, .activate), model.start(.archive)]
                    service.listHold.release()
                }
                for task in tasks {
                    await task.value
                }
                let expected: [UInt64]
                switch ending {
                case "read":
                    let gone: [UInt64] = command == .next ? [last + 1] : [last, last + 1]
                    expected = (1...5).filter { !gone.contains($0) }
                case "failed":
                    expected = [1, 2, 3, 4, 5]
                default:
                    expected = [2, 3, 4, 5]
                }
                XCTAssertEqual(service.ids(in: 10), expected, "\(command), \(ending)")
                XCTAssertNil(model.commandOrder.running, "\(command), \(ending)")
            }
        }
    }

    /// A row clicked right after `j` or `⇧j` past the last row read, before
    /// anything else ran: the step is given up, also when the row clicked
    /// needs no more rows to step on from.
    func testAClickRightAfterAStepToARowStillToBeRead() async throws {
        for command in [MailCommand.next, .extendSelectionDown] {
            let (service, model) = await makeApp(inbox: [1, 2, 3, 4, 5], pageSize: 2)
            while model.list.rows.count < 4 {
                let isRead: Bool = await model.list.readOn()
                XCTAssertTrue(isRead)
            }
            // Not opened, which would read on.
            model.list.select(4)
            XCTAssertFalse(model.list.reachedEnd)
            let tasks: [Task<Void, Never>] = [model.start(command), model.startClick(1, .activate)]
            for task in tasks {
                await task.value
            }
            XCTAssertEqual(model.list.selectedID, 1, "\(command)")
            XCTAssertEqual(model.reader.state.row?.id, 1, "\(command)")
            XCTAssertTrue(model.list.multi.isEmpty, "\(command)")
            await model.start(.trash).value
            XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5], "\(command)")
        }
    }

    // MARK: Questions and pickers

    /// Delete in Trash asks, and Move opens its picker: the key after it
    /// neither waits for the answer nor gives it, and does nothing to the conversation.
    func testAQuestionIsNotAnsweredByTheNextKey() async {
        for yields in [false, true] {
            let (service, model) = await makeApp(showing: 12, opened: 31)
            var tasks: [Task<Void, Never>] = []
            // Once the question is open the window's own shortcuts are off.
            for command in [MailCommand.trash, .trash, .archive] where !model.suspendsWindowShortcuts {
                tasks.append(model.start(command))
                if yields {
                    await Task.yield()
                }
            }
            for task in tasks {
                await task.value
            }
            XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.rows.map(\.id), [31], "yields: \(yields)")
            XCTAssertEqual(service.ids(in: 12), [31, 32])
            XCTAssertNil(model.commandOrder.running)

        }
        let (service, model) = await makeApp()
        let picking: Task<Void, Never> = model.start(.move)
        XCTAssertNotNil(model.movePicker, "open at the key press")
        XCTAssertTrue(model.suspendsWindowShortcuts, "later keys are the picker's")
        await picking.value
        XCTAssertEqual(service.ids(in: 10).count, 5)
        XCTAssertNil(model.commandOrder.running)
    }

    // MARK: Select All

    /// ⌘A and at once Delete takes the whole list, loaded or not, with one Undo.
    func testSelectAllAndDelete() async {
        for pageSize in [UInt32(50), 2] {
            for yields in [false, true] {
                let (service, model) = await makeApp(pageSize: pageSize)
                await give([.selectAll, .trash], yields: yields, to: model)
                let name: String = "page: \(pageSize), yields: \(yields)"
                XCTAssertEqual(service.ids(in: 10), [], name)
                XCTAssertEqual(model.undo.history.entries.count, 1, name)
                await model.start(.undo).value
                XCTAssertEqual(service.ids(in: 10).sorted(), [1, 2, 3, 4, 5], name)
            }
        }
    }

    /// The rest of the list cannot be read, or another mailbox is opened
    /// before it is: nothing is deleted in either.
    func testSelectAllThatDoesNotGetThere() async throws {
        let (failing, unread) = await makeApp(pageSize: 2)
        failing.failList(with: CocoaError(.fileReadUnknown))
        await give([.selectAll, .trash], to: unread)
        XCTAssertEqual(failing.ids(in: 10), [1, 2, 3, 4, 5])
        XCTAssertEqual(unread.undo.history.entries.count, 0)

        for isClick in [false, true] {
            let (service, model) = await makeApp(pageSize: 2)
            service.listHold.holdNext()
            var tasks: [Task<Void, Never>] = [model.start(.selectAll)]
            try await QuickReplyFixtures.waitUntil { service.listHold.isHolding }
            if isClick {
                tasks.append(model.start(.trash))
                tasks.append(model.startSelecting(.mailbox(id: 20)))
            } else {
                // Nothing waits yet: the Inbox need not wait for the rest of the list.
                let opening: Task<Void, Never> = model.start(.goToInbox)
                await opening.value
                XCTAssertEqual(model.list.source, .smart(.allInboxes))
                tasks.append(model.start(.trash))
            }
            service.listHold.release()
            for task in tasks {
                await task.value
            }
            XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5], "click: \(isClick)")
            XCTAssertEqual(service.ids(in: 20), [41], "click: \(isClick)")
            XCTAssertTrue(model.list.multi.isEmpty)
        }
    }

    // MARK: Another mailbox

    /// `g` `i` and at once Delete, in one account and across two: the folder
    /// left loses nothing. With `j` in between the first row of the new list goes.
    func testAMailboxChangeAndAMove() async {
        for (folder, opened, others) in [(Int64(11), UInt64(21), [UInt64(21), 22]), (21, 51, [51, 52])] {
            for yields in [false, true] {
                for action in [MailCommand.trash, .archive] {
                    let name: String = "\(folder), \(action), yields: \(yields)"
                    let (service, model) = await makeApp(showing: folder, opened: opened)
                    await give([.goToInbox, action], yields: yields, to: model)
                    XCTAssertEqual(service.ids(in: folder), others, name)
                    XCTAssertEqual(service.ids(in: 10).count + service.ids(in: 20).count, 6, name)
                    XCTAssertEqual(model.undo.history.entries.count, 0, name)

                    await model.selectMailbox(folder)
                    await model.open(opened)
                    await give([.goToInbox, .next, action], yields: yields, to: model)
                    XCTAssertEqual(service.ids(in: folder), others, name)
                    XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5], name)
                    XCTAssertEqual(model.undo.history.entries.count, 1, name)
                }
            }
        }
    }

    /// The same for a mailbox or a saved search clicked in the sidebar and one chosen in the palette.
    func testAMailboxChosenWithThePointer() async throws {
        for way in ["sidebar", "palette"] {
            let (service, model) = await makeApp(showing: 11, opened: 21)
            let selection: SidebarSelection = .mailbox(id: 20)
            let opening: Task<Void, Never>
            if way == "sidebar" {
                opening = model.startSelecting(selection)
            } else {
                model.openPalette()
                let entry: PaletteEntry = try XCTUnwrap(model.palette.entries.first { $0.action == .goTo(selection) })
                opening = model.startPaletteEntry(entry)
            }
            await give([.trash, .next, .archive], to: model)
            await opening.value
            XCTAssertEqual(service.ids(in: 11), [21, 22], way)
            XCTAssertEqual(service.ids(in: 20), [], way)
            XCTAssertEqual(service.ids(in: 10).count, 5, way)
            XCTAssertFalse(model.palette.isOpen)
        }
    }

    /// The new mailbox cannot be read: what waited touches nothing in it or in the one left.
    func testAMailboxThatCannotBeRead() async {
        let (service, model) = await makeApp(showing: 11, opened: 21)
        service.failList(with: CocoaError(.fileReadUnknown))
        let opening: Task<Void, Never> = model.startSelecting(.mailbox(id: 10))
        await give([.next, .trash], to: model)
        await opening.value
        XCTAssertNotNil(model.list.loadError)
        XCTAssertEqual(service.ids(in: 11), [21, 22])
        XCTAssertEqual(service.ids(in: 10).count, 5)
        XCTAssertNil(model.commandOrder.running)
    }

    /// Esc out of a search and at once Delete: the result is not deleted.
    func testLeavingASearchAndAMove() async throws {
        for yields in [false, true] {
            let (service, model) = await makeApp()
            service.setSearchHits("budget", [21, 22])
            await model.applySearch("budget")
            await model.open(21)
            await give([.clearSearch, .trash], yields: yields, to: model)
            XCTAssertEqual(service.ids(in: 11), [21, 22], "yields: \(yields)")
            XCTAssertEqual(service.ids(in: 10).count, 5)
            XCTAssertEqual(model.list.source, .mailbox(id: 10))
        }
    }

    // MARK: Clicks

    /// A click while a second Archive waits: that one is dropped, the row
    /// clicked opens at once, and a key after it acts on that row without waiting.
    func testAClickWhileACommandWaits() async throws {
        let (service, model) = await makeApp()
        let hold: FirstCallHold = holdArchive(service)
        var tasks: [Task<Void, Never>] = [model.start(.archive), model.start(.archive)]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        tasks.append(model.startClick(4, .activate))
        XCTAssertEqual(model.list.selectedID, 4)
        await model.start(.archive).value
        XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 5], "before the first one is over")
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [2, 3, 5])
        XCTAssertEqual(model.list.selectedID, 5, "it stays where the user went")
        XCTAssertEqual(model.undo.history.entries.count, 2)
    }

    /// A click on the row that is leaving, or one that adds to the
    /// selection it is in: Archive after it does not move that row twice.
    func testAClickOnTheRowThatLeaves() async throws {
        for (row, click, left) in [(UInt64(1), RowClick.Action.activate, [UInt64(3), 4, 5]), (4, .toggleSelection, [2, 3, 5])] {
            let (service, model) = await makeApp()
            let hold: FirstCallHold = holdArchive(service)
            var tasks: [Task<Void, Never>] = [model.start(.archive)]
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            tasks += [model.startClick(row, click), model.start(.archive)]
            hold.release()
            for task in tasks {
                await task.value
            }
            XCTAssertEqual(service.ids(in: 10), left, "\(click)")
            XCTAssertEqual(count("archiveThread", service), 2, "\(click)")
        }
    }

    /// A click while ⌘A loads the rest of the list: it is given up, and Delete takes the row clicked.
    func testAClickDuringSelectAll() async throws {
        let (service, model) = await makeApp(pageSize: 2)
        service.listHold.holdNext()
        let selecting: Task<Void, Never> = model.start(.selectAll)
        try await QuickReplyFixtures.waitUntil { service.listHold.isHolding }
        let waiting: Task<Void, Never> = model.start(.archive)
        let clicking: Task<Void, Never> = model.startClick(2, .activate)
        await model.start(.trash).value
        service.listHold.release()
        for task in [selecting, waiting, clicking] {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [1, 3, 4, 5])
        XCTAssertTrue(model.list.multi.isEmpty)
    }

    /// What somebody can choose while a command is under way.
    private enum Choice: String, CaseIterable {
        case click, tab, sidebar
    }

    /// Something chosen just before the first of two moves arrives drops the
    /// second. Chosen just after, that one has its conversation already, the
    /// next in the list. What was chosen is left alone either way.
    func testAChoiceAsTheNextCommandBegins() async throws {
        for choice in Choice.allCases {
            for isBefore in [true, false] {
                let (service, model) = await makeApp(inbox: [7, 8, 9], opened: 7)
                await model.openInNewTab(9)
                model.tabs.selectMailbox()
                let choose: @MainActor @Sendable () async -> Void = {
                    switch choice {
                    case .click:
                        await model.startClick(9, .activate).value
                    case .tab:
                        XCTAssertTrue(model.handleTabKey(.select(2)))
                    case .sidebar:
                        await model.startSelecting(.mailbox(id: 12)).value
                    }
                }
                let chosen: XCTestExpectation = expectation(description: "\(choice.rawValue), before: \(isBefore)")
                if isBefore {
                    // On the main actor's list before the move comes back to it.
                    service.archiveThreadHook = {
                        Task { @MainActor in
                            await choose()
                            chosen.fulfill()
                        }
                    }
                } else {
                    withObservationTracking {
                        _ = model.list.selectedID
                    } onChange: {
                        Task { @MainActor in
                            await choose()
                            chosen.fulfill()
                        }
                    }
                }
                await give([.archive, .trash], to: model)
                await fulfillment(of: [chosen], timeout: 5)
                let name: String = "\(choice.rawValue), before: \(isBefore)"
                XCTAssertEqual(service.ids(in: 10), isBefore ? [8, 9] : [9], name)
                XCTAssertEqual(service.ids(in: 12).filter { $0 > 30 }, [31, 32], name)
                XCTAssertEqual(count("trashThread", service), isBefore ? 0 : 1, name)
                XCTAssertNil(model.commandOrder.running, name)
                XCTAssertFalse(model.commandOrder.hasWaiting, name)
            }
        }
    }

    // MARK: Tabs and windows

    /// Archive twice in a mail tab: the second takes what comes in front, as
    /// it does when the first is waited for. A tab chosen meanwhile is left alone.
    func testMovesInATab() async throws {
        let (service, model) = await makeApp()
        await model.openInNewTab(3)
        await give([.archive, .archive], to: model)
        XCTAssertEqual(service.ids(in: 10), [2, 4, 5])
        XCTAssertEqual(count("archiveThread", service), 2)

        await model.openInNewTab(5)
        model.tabs.selectMailbox()
        await model.open(2)
        let hold: FirstCallHold = holdArchive(service)
        let tasks: [Task<Void, Never>] = [model.start(.archive), model.start(.archive)]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        XCTAssertTrue(model.handleTabKey(.select(2)))
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10), [4, 5], "not 5, whose tab came in front")
        XCTAssertNotNil(model.tabs.active)
    }

    /// A conversation archived in its tab while the list behind has the
    /// cursor on it: the second command does not take it once more.
    func testAMoveInTheTabOfTheSelectedRow() async throws {
        let (service, model) = await makeApp()
        await model.openInNewTab(1)
        await give([.archive, .trash], to: model)
        XCTAssertEqual(service.ids(in: 10), [2, 3, 4, 5])
        XCTAssertEqual(count("archiveThread", service), 1)
        XCTAssertEqual(count("trashThread", service), 0)
    }

    /// Open in New Tab, or ⌥-click, and at once Archive: the tab's conversation goes, and its tab.
    func testOpeningATabAndAMove() async throws {
        for isClick in [false, true] {
            let (service, model) = await makeApp()
            let row: UInt64 = isClick ? 3 : 1
            let opening: Task<Void, Never> = isClick ? model.startClick(3, .openInTab) : model.start(.openInNewTab)
            await model.start(.archive).value
            await opening.value
            XCTAssertEqual(service.ids(in: 10), (1...5).filter { $0 != row }, "click: \(isClick)")
            XCTAssertNil(model.tabs.active, "click: \(isClick)")
        }
    }

    /// Archive twice in a message window moves its conversation once, and a
    /// command there does not wait for the main window's.
    func testMovesInAMessageWindow() async throws {
        let (service, model) = await makeApp()
        await model.openInWindow(3)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        let hold: FirstCallHold = holdArchive(service)
        let moving: Task<Void, Never> = model.start(.archive)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        model.messageWindows.focus(window.id)
        await give([.archive, .archive], to: model)
        XCTAssertEqual(service.ids(in: 10), [1, 2, 4, 5], "before the main window's is over")
        hold.release()
        await moving.value
        XCTAssertEqual(service.ids(in: 10), [2, 4, 5])
        XCTAssertEqual(count("archiveThread", service), 2)
    }

    /// Delete twice in the Outbox cancels two messages, each once.
    func testTwoDeletesInTheOutbox() async {
        let (service, model) = await makeApp()
        for (id, time) in [(Int64(60), Int64(1_700_000_300)), (61, 1_700_000_200), (62, 1_700_000_100)] {
            service.addOutboxEntry(
                id: id, accountID: 1, subject: "Waiting", to: [Person(name: "Anna", email: "anna@example.com")], queuedAt: time)
        }
        await model.outbox.refresh()
        await model.select(.outbox)
        await model.perform(.next)
        await give([.trash, .trash], to: model)
        XCTAssertEqual(count("outgoingToDraft", service), 2)
        XCTAssertEqual(model.outbox.entries.count, 1)
    }

    // MARK: The order itself

    /// Every command either waits for a slow Archive and leaves with it when that is refused, or runs at once.
    func testEveryCommandComesToAnEnd() async throws {
        // Add Account waits for nothing and has nothing to do with the list.
        for command in MailCommand.allCases where command != .addAccount {
            let (service, model) = await makeApp()
            let hold: FirstCallHold = holdArchive(service)
            service.failActions(with: CocoaError(.fileWriteNoPermission))
            let moving: Task<Void, Never> = model.start(.archive)
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            let given: Task<Void, Never> = model.start(command)
            hold.release()
            await moving.value
            await given.value
            XCTAssertNil(model.commandOrder.running, "\(command)")
            XCTAssertFalse(model.commandOrder.hasWaiting, "\(command)")
            XCTAssertEqual(service.ids(in: 10), [1, 2, 3, 4, 5], "\(command)")
        }
    }
}
