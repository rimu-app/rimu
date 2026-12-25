import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Each window has its own question: none takes the place of another one,
/// closes it or gets its answer.
@MainActor
final class WindowQuestionTests: XCTestCase {
    /// The Inbox with 7 open in the main window, and the Trash's 31 and 32 in windows of their own.
    ///
    /// - Returns: The fake, the app and the two windows.
    private func makeApp() async throws -> (FakeMailService, AppModel, [MailTab]) {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.selectMailbox(12)
        await model.openInWindow(31)
        await model.openInWindow(32)
        await model.selectMailbox(10)
        await model.open(7)
        XCTAssertEqual(model.messageWindows.windows.count, 2)
        return (service, model, model.messageWindows.windows)
    }

    /// Ask in the main window and in a message window; the main window's is still counted for when the other comes.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    ///   - window: The message window.
    private func askInBoth(_ service: FakeMailService, _ model: AppModel, _ window: MailTab) async throws {
        service.callHold.holdNext()
        let main: Task<Void, Never> = model.startEmptyingTrash(.smart(.trash))
        try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
        model.messageWindows.focus(window.id)
        await model.start(.trash).value
        XCTAssertNotNil(model.deletionRequest(in: .message(window.id)))
        XCTAssertNil(model.deletionRequest(in: model.mainWindow))
        service.callHold.cancel()
        await main.value
    }

    /// A question that comes later leaves the one in the other window, and
    /// Cancel in one of them is no answer to the other.
    func testTwoWindowsAskAtTheSameTime() async throws {
        for cancelsMainFirst in [true, false] {
            let (service, model, windows) = try await makeApp()
            let window: UUID = windows[0].id
            try await askInBoth(service, model, windows[0])
            let asked: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: .message(window)))
            XCTAssertEqual(asked.rows.map(\.id), [31])
            XCTAssertEqual(model.deletionRequest(in: model.mainWindow)?.plan.messages, 2)
            XCTAssertTrue(model.suspendsShortcuts(in: .message(window)))
            XCTAssertTrue(model.suspendsWindowShortcuts)
            XCTAssertFalse(model.suspendsShortcuts(in: .message(windows[1].id)), "the third window asks nothing")
            XCTAssertTrue(model.handleDeletionKey(.close, in: cancelsMainFirst ? model.mainWindow : .message(window)))
            XCTAssertEqual(model.suspendsWindowShortcuts, !cancelsMainFirst)
            XCTAssertEqual(model.suspendsShortcuts(in: .message(window)), cancelsMainFirst)
            model.cancelDeletion(in: cancelsMainFirst ? .message(window) : model.mainWindow)
            XCTAssertTrue(model.deletion.requests.isEmpty)
            XCTAssertEqual(service.ids(in: 12), [31, 32])
            XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        }
    }

    /// The answer in a window deletes what that window asked about.
    func testEachAnswerIsForItsOwnQuestion() async throws {
        let (service, model, windows) = try await makeApp()
        try await askInBoth(service, model, windows[0])
        model.messageWindows.focus(windows[1].id)
        await model.start(.trash).value
        XCTAssertEqual(model.deletion.requests.count, 3)
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(in: .message(windows[1].id))))
        XCTAssertEqual(service.ids(in: 12), [31])
        XCTAssertNotNil(model.deletionRequest(in: .message(windows[0].id)))
        XCTAssertNotNil(model.deletionRequest(in: model.mainWindow))
        let main: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        await model.confirmDeletion(main)
        XCTAssertEqual(service.ids(in: 12), [])
        XCTAssertNotNil(model.deletionRequest(in: .message(windows[0].id)))
        await model.confirmDeletion(main)
        XCTAssertEqual(service.batches.deletions.count, 2, "an answer counts once")
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// A window keeps the question it has when another one was counted for it too.
    func testALaterQuestionLeavesTheFirst() async throws {
        let (service, model, _) = try await makeApp()
        await model.askToEmptyTrash(.smart(.trash))
        let first: DeletionRequest = try XCTUnwrap(model.deletionRequest(in: model.mainWindow))
        await model.askToEmptyTrash(.mailboxes([12]))
        XCTAssertEqual(model.deletionRequest(in: model.mainWindow), first)
        XCTAssertEqual(service.ids(in: 12), [31, 32])
    }

    /// What asks in a window, or opens a picker there.
    private enum Asking: CaseIterable {
        /// Delete on a message in Trash, in a message window.
        case deleteInMessageWindow
        /// The same in the main window.
        case delete
        /// Empty Trash.
        case emptyTrash
        /// Delete for Good in a row's menu.
        case rowMenu
        /// The deletion of a folder.
        case folder
        /// The label picker.
        case label
        /// The Move picker, from a row's menu.
        case move

        /// Whether something is read before it shows, so that the window can close meanwhile.
        var isCounted: Bool {
            switch self {
            case .deleteInMessageWindow, .delete, .emptyTrash, .rowMenu, .folder, .label:
                return true
            case .move:
                return false
            }
        }
    }

    /// When a window closes.
    private enum Closing: CaseIterable {
        /// In the step of the click or key, before the command's task runs.
        case atOnce
        /// While the core counts.
        case whileCounting
        /// Once it shows.
        case onScreen
    }

    /// Ask for something in its window.
    ///
    /// - Parameters:
    ///   - asking: What.
    ///   - model: The app.
    ///   - window: The message window with 31.
    /// - Returns: The task.
    private func ask(_ asking: Asking, _ model: AppModel, _ window: MailTab) -> Task<Void, Never> {
        /// Choose an item of a row's menu.
        func choose(_ item: RowMenuItem, on target: RowMenuTarget) -> Task<Void, Never> {
            model.rowMenu = RowMenuState(target: target, entries: [.item(item, enabled: true)], point: .zero, highlighted: nil)
            return model.startRowMenu(model.rowMenuPress(item))
        }
        switch asking {
        case .deleteInMessageWindow:
            model.messageWindows.focus(window.id)
            return model.start(.trash)
        case .delete:
            return model.start(.trash)
        case .emptyTrash:
            return model.startEmptyingTrash(.smart(.trash))
        case .rowMenu:
            return choose(.deleteForGood, on: .conversation(32))
        case .folder:
            return choose(.deleteFolder, on: .folder(.folder(accountID: 1, mailboxID: 13)))
        case .label:
            return model.start(.label)
        case .move:
            return choose(.move, on: .conversation(8))
        }
    }

    /// A window that closes takes what was asked for in it along, whenever
    /// that is: nothing comes up there, in the other window, or in the main
    /// window opened again. What the other window asks stays.
    func testAWindowThatClosesTakesItsQuestionAlong() async throws {
        for asking in Asking.allCases {
            for closing in Closing.allCases where asking.isCounted || closing != .whileCounting {
                for otherAsks in [false, true] {
                    let name: String = "\(asking), \(closing), other asks: \(otherAsks)"
                    let (service, model) = await CommandOrderFixtures.makeApp(usesLabels: true)
                    service.addMailbox(id: 13, accountID: 1, name: "Receipts", kind: .folder)
                    service.deleteSummaries[13] = FolderDeleteSummary(conversations: 3, subfolders: [], rules: 0)
                    await model.sidebar.load()
                    await model.selectMailbox(12)
                    await model.openInWindow(31)
                    await model.selectMailbox(10)
                    await model.open(7)
                    let tab: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
                    let own: MailWindow = asking == .deleteInMessageWindow ? .message(tab.id) : model.mainWindow
                    let isMain: Bool = own == model.mainWindow
                    let other: MailWindow = isMain ? .message(tab.id) : model.mainWindow
                    if otherAsks {
                        await ask(isMain ? .deleteInMessageWindow : .emptyTrash, model, tab).value
                        model.messageWindows.blur(tab.id)
                        XCTAssertNotNil(model.question(in: other), name)
                    }
                    if asking == .delete || asking == .rowMenu {
                        await model.selectMailbox(12)
                        await model.open(32)
                    }
                    if closing == .whileCounting {
                        service.callHold.holdNext()
                    }
                    let task: Task<Void, Never> = ask(asking, model, tab)
                    switch closing {
                    case .atOnce:
                        break
                    case .whileCounting:
                        try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
                        XCTAssertTrue(model.questions.areExpected(in: own), name)
                    case .onScreen:
                        await task.value
                        XCTAssertTrue(model.question(in: own) != nil || model.movePicker != nil, name)
                        model.closeMovePicker()
                    }
                    model.leaveQuestions(of: own)
                    if !isMain {
                        model.messageWindows.windowClosed(tab.id)
                    }
                    XCTAssertFalse(model.isOpen(own), name)
                    service.callHold.cancel()
                    await task.value
                    XCTAssertNil(model.question(in: own), name)
                    XCTAssertNil(model.movePicker, name)
                    XCTAssertEqual(model.question(in: other) != nil, otherAsks, name)
                    XCTAssertEqual(model.deletion.requests.count, otherAsks ? 1 : 0, name)
                    if isMain {
                        XCTAssertNil(model.question(in: model.mainWindow), "opened again: \(name)")
                    }
                    XCTAssertFalse(model.questions.areExpected(in: own), name)
                    XCTAssertFalse(model.questions.areExpected(in: model.mainWindow), name)
                    XCTAssertEqual(service.ids(in: 12), [31, 32], name)
                    XCTAssertEqual(service.ids(in: 10), [7, 8, 9], name)
                }
            }
        }
    }

    /// A command that waits in a window for another one does not begin once that is closed.
    func testWhatWaitsInAWindowThatClosesIsDropped() async throws {
        for isMain in [true, false] {
            let (service, model) = await CommandOrderFixtures.makeApp()
            await model.selectMailbox(12)
            await model.openInWindow(31)
            let tab: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
            await model.open(32)
            if !isMain {
                model.messageWindows.focus(tab.id)
            }
            service.callHold.holdNext()
            let star: Task<Void, Never> = model.start(.toggleStar)
            let waiting: Task<Void, Never> = model.start(.trash)
            model.leaveQuestions(of: model.windowInFront)
            if !isMain {
                model.messageWindows.windowClosed(tab.id)
            }
            service.callHold.cancel()
            await star.value
            await waiting.value
            XCTAssertTrue(model.deletion.requests.isEmpty, "main: \(isMain)")
            XCTAssertEqual(service.ids(in: 12), [31, 32])
        }
    }

    /// A quit asks in front of what the window asks already, and that is
    /// there again after its answer; one still counted for comes then too.
    func testAQuitsQuestionLeavesTheOthers() async throws {
        for isCounted in [true, false] {
            let (service, model, _) = try await makeApp()
            if !isCounted {
                service.callHold.holdNext()
            }
            let asking: Task<Void, Never> = model.startEmptyingTrash(.smart(.trash))
            if isCounted {
                await asking.value
            } else {
                try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
            }
            await model.start(.compose).value
            let draft: UUID = try XCTUnwrap(model.compose.models.keys.first)
            model.openPalette()
            let quit: QuitWork = model.quitWork(timeout: .seconds(1))
            let answer: Task<QuitAnswer, Never> = Task { await quit.ask(draft) }
            try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
            service.callHold.cancel()
            await asking.value
            XCTAssertFalse(model.palette.isOpen)
            guard case .quit = model.question(in: model.mainWindow) else {
                return XCTFail("the quit asks first")
            }
            model.quitQuestion.answer(.cancel)
            let given: QuitAnswer = await answer.value
            XCTAssertEqual(given, .cancel)
            guard case .deletion = model.question(in: model.mainWindow) else {
                return XCTFail("the first question is there again, counted: \(isCounted)")
            }
        }
    }
}
