import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Every pair of commands, given one right after the other, with a question
/// open or being prepared in the main window or in a message window: in the
/// window of the question they touch no mail, in the other one they do what
/// they do without it. The question is still there afterwards.
@MainActor
final class CommandTwoWindowTests: XCTestCase {
    /// How far the question is.
    private enum Stage: CaseIterable {
        /// The core still counts for it.
        case prepared
        /// It is on screen.
        case onScreen
    }

    /// One of the two windows.
    private enum Side: CaseIterable {
        /// The main window, with the Inbox and 7 open.
        case main
        /// A message window.
        case messageWindow
    }

    /// The app with both windows, a question in one of them, after two commands.
    @MainActor
    private struct Outcome {
        /// The mail: what is in each mailbox, read and starred.
        let mail: [String]
        /// Whether the question is on screen at the end.
        let isAsking: Bool
    }

    /// The commands given: all, or without those that have a twin (`CommandPairTestCase.twin`).
    private var commands: [MailCommand] {
        MailCommand.allCases.filter {
            $0 != .addAccount && (CommandPairTestCase.comparesAll || CommandPairTestCase.twin(of: $0) == nil)
        }
    }

    /// The commands given second: all with `RIMU_ALL_PAIRS=1`, else one that
    /// moves mail, one that marks it and one that opens a text.
    private var seconds: [MailCommand] {
        CommandPairTestCase.comparesAll ? commands : [.trash, .toggleStar, .compose]
    }

    /// The mail when nothing was done to it.
    ///
    /// - Returns: As in `Outcome.mail`.
    private func untouched() async -> [String] {
        let (service, model) = await CommandOrderFixtures.makeApp()
        return Self.mail(service, model)
    }

    /// The mail alone, of all there is to compare.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    /// - Returns: What is in each mailbox, and each message's marks.
    private static func mail(_ service: FakeMailService, _ model: AppModel) -> [String] {
        CommandOrderFixtures.state(service, model).filter { $0.hasPrefix("mailbox") || $0.hasPrefix("message") }
    }

    /// Give two commands in a window.
    ///
    /// - Parameters:
    ///   - pair: The commands.
    ///   - side: The window they are given in.
    ///   - question: The window with the question and how far it is; `nil` for none.
    /// - Returns: What came of it.
    private func give(
        _ pair: (MailCommand, MailCommand), in side: Side, question: (side: Side, stage: Stage)?
    ) async throws -> Outcome {
        let (service, model) = await CommandOrderFixtures.makeApp()
        // Only a message in Trash is asked about in its window.
        let asksInWindow: Bool = question?.side == .messageWindow
        await model.selectMailbox(asksInWindow ? 12 : 11)
        await model.openInWindow(asksInWindow ? 31 : 21)
        await model.selectMailbox(10)
        await model.open(7)
        let window: UUID = try XCTUnwrap(model.messageWindows.windows.first).id
        /// Give a window the keyboard.
        func focus(_ side: Side) {
            switch side {
            case .main:
                model.messageWindows.blur(window)
            case .messageWindow:
                model.messageWindows.focus(window)
            }
        }
        var tasks: [Task<Void, Never>] = []
        if let question {
            focus(question.side)
            if question.stage == .prepared {
                service.callHold.holdNext()
            }
            switch question.side {
            case .main:
                tasks = [model.startEmptyingTrash(.smart(.trash))]
            case .messageWindow:
                tasks = [model.start(.trash)]
            }
            switch question.stage {
            case .prepared:
                try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
            case .onScreen:
                await tasks[0].value
            }
        }
        focus(side)
        tasks += [model.start(pair.0), model.start(pair.1)]
        for task in tasks.suffix(2) {
            await task.value
        }
        service.callHold.cancel()
        for task in tasks {
            await task.value
        }
        return Outcome(
            mail: Self.mail(service, model),
            isAsking: question.map { model.deletionRequest(in: $0.side == .main ? model.mainWindow : .message(window)) != nil } ?? false)
    }

    /// In the window of the question nothing happens to the mail.
    func testInTheWindowOfTheQuestion() async throws {
        let untouched: [String] = await untouched()
        for side in Side.allCases {
            for stage in Stage.allCases {
                for first in commands {
                    for second in seconds {
                        let outcome: Outcome = try await give((first, second), in: side, question: (side, stage))
                        XCTAssertEqual(outcome.mail, untouched, "\(side), \(stage): \(first), \(second)")
                        XCTAssertTrue(outcome.isAsking, "\(side), \(stage): \(first), \(second)")
                    }
                }
            }
        }
    }

    /// In the other window the commands do what they do without a question.
    func testInTheOtherWindow() async throws {
        let untouched: [String] = await untouched()
        for (side, other) in [(Side.main, Side.messageWindow), (.messageWindow, .main)] {
            var changed: Int = 0
            for first in commands {
                for second in seconds {
                    let expected: Outcome = try await give((first, second), in: side, question: nil)
                    changed += expected.mail == untouched ? 0 : 1
                    for stage in Stage.allCases {
                        let name: String = "\(side), \(stage) in the other: \(first), \(second)"
                        let outcome: Outcome = try await give((first, second), in: side, question: (other, stage))
                        XCTAssertEqual(outcome.mail, expected.mail, name)
                        XCTAssertTrue(outcome.isAsking, name)
                    }
                }
            }
            XCTAssertGreaterThan(changed, commands.count, "the commands do something: \(side)")
        }
    }
}
