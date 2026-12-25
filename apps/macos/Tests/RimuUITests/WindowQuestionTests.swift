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
        XCTAssertNotNil(model.deletionRequest(inMessageWindow: window.id))
        XCTAssertNil(model.deletionRequest(inMessageWindow: nil))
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
            let asked: DeletionRequest = try XCTUnwrap(model.deletionRequest(inMessageWindow: window))
            XCTAssertEqual(asked.rows.map(\.id), [31])
            XCTAssertEqual(model.deletionRequest(inMessageWindow: nil)?.plan.messages, 2)
            XCTAssertTrue(model.suspendsShortcuts(inMessageWindow: window))
            XCTAssertTrue(model.suspendsWindowShortcuts)
            XCTAssertFalse(model.suspendsShortcuts(inMessageWindow: windows[1].id), "the third window asks nothing")
            XCTAssertTrue(model.handleDeletionKey(.close, inMessageWindow: cancelsMainFirst ? nil : window))
            XCTAssertEqual(model.suspendsWindowShortcuts, !cancelsMainFirst)
            XCTAssertEqual(model.suspendsShortcuts(inMessageWindow: window), cancelsMainFirst)
            model.cancelDeletion(inMessageWindow: cancelsMainFirst ? window : nil)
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
        await model.confirmDeletion(try XCTUnwrap(model.deletionRequest(inMessageWindow: windows[1].id)))
        XCTAssertEqual(service.ids(in: 12), [31])
        XCTAssertNotNil(model.deletionRequest(inMessageWindow: windows[0].id))
        XCTAssertNotNil(model.deletionRequest(inMessageWindow: nil))
        let main: DeletionRequest = try XCTUnwrap(model.deletionRequest(inMessageWindow: nil))
        await model.confirmDeletion(main)
        XCTAssertEqual(service.ids(in: 12), [])
        XCTAssertNotNil(model.deletionRequest(inMessageWindow: windows[0].id))
        await model.confirmDeletion(main)
        XCTAssertEqual(service.batches.deletions.count, 2, "an answer counts once")
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
    }

    /// A window keeps the question it has when another one was counted for it too.
    func testALaterQuestionLeavesTheFirst() async throws {
        let (service, model, _) = try await makeApp()
        await model.askToEmptyTrash(.smart(.trash))
        let first: DeletionRequest = try XCTUnwrap(model.deletionRequest(inMessageWindow: nil))
        await model.askToEmptyTrash(.mailboxes([12]))
        XCTAssertEqual(model.deletionRequest(inMessageWindow: nil), first)
        XCTAssertEqual(service.ids(in: 12), [31, 32])
    }

    /// A closed window takes its own question along, also one still counted for, and no other.
    func testAWindowThatClosesTakesItsQuestionAlong() async throws {
        for isMain in [true, false] {
            for isCounted in [true, false] {
                let name: String = "main: \(isMain), counted: \(isCounted)"
                let (service, model, windows) = try await makeApp()
                let closing: UUID? = isMain ? nil : windows[0].id
                let staying: UUID? = isMain ? windows[0].id : nil
                /// Ask in a window.
                func ask(in window: UUID?) -> Task<Void, Never> {
                    guard let window else {
                        return model.startEmptyingTrash(.smart(.trash))
                    }
                    model.messageWindows.focus(window)
                    return model.start(.trash)
                }
                await ask(in: staying).value
                if !isCounted {
                    service.callHold.holdNext()
                }
                let asking: Task<Void, Never> = ask(in: closing)
                if isCounted {
                    await asking.value
                    XCTAssertNotNil(model.question(inMessageWindow: closing), name)
                } else {
                    try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
                }
                model.leaveQuestions(ofMessageWindow: closing)
                service.callHold.cancel()
                await asking.value
                XCTAssertNil(model.question(inMessageWindow: closing), name)
                XCTAssertNotNil(model.question(inMessageWindow: staying), name)
                XCTAssertFalse(model.questions.areExpected(in: closing), name)
            }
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
            guard case .quit = model.question(inMessageWindow: nil) else {
                return XCTFail("the quit asks first")
            }
            model.quitQuestion.answer(.cancel)
            let given: QuitAnswer = await answer.value
            XCTAssertEqual(given, .cancel)
            guard case .deletion = model.question(inMessageWindow: nil) else {
                return XCTFail("the first question is there again, counted: \(isCounted)")
            }
        }
    }
}
