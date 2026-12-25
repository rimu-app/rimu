import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A command, or a menu's choice that asks a question only after it has
/// counted; then something chosen with the pointer or a step of the
/// selection; then a command that removes mail. All three come in the same
/// moment, while the core is still at the first, or while the open
/// conversation is still read. What is gone is what was
/// meant at each press (`IntendedMail`).
@MainActor
final class CommandTripleTests: CommandPairTestCase {
    /// How fast the core is.
    private enum Pace: String, CaseIterable {
        /// It answers at once.
        case fast
        /// It is still at the first step when the last is given.
        case slow
        /// It still reads the conversation that was opened before the first.
        case loading
    }

    /// What comes first: every command, "Empty Trash…" with its question on
    /// the way or on screen, and an Undo that opens a window or the reply box.
    private var firsts: [GivenStep] {
        MailCommand.allCases.filter { $0 != .addAccount && (Self.comparesAll || Self.twin(of: $0) == nil) }
            .map(GivenStep.key) + [.emptyTrash, .emptyTrashQuestion, .undoSend, .undoReply]
    }

    /// What is chosen in between, where it can be.
    ///
    /// - Parameter place: Where the commands are given.
    /// - Returns: The steps.
    private func choices(at place: Place) -> [GivenStep] {
        switch place {
        case .inbox, .search:
            return RowClick.Action.allCases.map { GivenStep.click(4, $0) } + [
                .tab(9), .key(.extendSelectionDown), .key(.toggleSelection), .key(.next),
            ]
        case .tab:
            return [.tab(nil), .tab(9), .key(.next)]
        }
    }

    /// The app at a place, with 9 in a tab behind what is in front, and for
    /// Undo Send a message sent just now.
    ///
    /// - Parameters:
    ///   - place: The place.
    ///   - first: What comes first.
    /// - Returns: The fake and the app.
    private func makeApp(at place: Place, for first: GivenStep) async throws -> (FakeMailService, AppModel) {
        let (service, model) = try await makeApp(at: place, desk: RecordingDesk())
        let shown: MailTab? = model.tabs.active
        let cursor: UInt64? = model.list.selectedID
        await model.openInNewTab(9)
        if let shown {
            model.tabs.activate(shown)
        } else {
            model.tabs.selectMailbox()
        }
        XCTAssertEqual(model.list.selectedID, cursor)
        if case .undoReply = first {
            await model.openQuickReply(.reply)
            let written: ComposeModel = try XCTUnwrap(model.activeReader.quickReply?.compose)
            written.setAddresses(.to, "anna@example.com")
            _ = await written.send()
            await model.queuedRefreshTask?.value
        }
        if case .undoSend = first {
            await model.start(.compose).value
            let written: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            CommandOrderFixtures.returnFromWindows(in: model)
            written.setAddresses(.to, "anna@example.com")
            _ = await written.send()
            await model.queuedRefreshTask?.value
        }
        return (service, model)
    }

    /// Whether a step can be taken: a row or a tab is clicked where it is
    /// seen, and a key reaches the window.
    ///
    /// - Parameters:
    ///   - step: The step.
    ///   - model: The app.
    /// - Returns: `false` when what is on screen does not have it.
    private func isPossible(_ step: GivenStep, in model: AppModel) -> Bool {
        switch step {
        case .key:
            return !model.suspendsWindowShortcuts
        case .click(let row, _):
            return !model.isCovered && model.tabs.active == nil && model.list.rows.contains { $0.id == row }
        case .tab(let row):
            return !model.isCovered && (row == nil || model.tabs.tabs.contains { $0.reader.state.row?.id == row })
        case .emptyTrash, .emptyTrashQuestion, .undoSend, .undoReply:
            return true
        }
    }

    /// Take a step.
    ///
    /// - Parameters:
    ///   - step: The step.
    ///   - model: The app.
    /// - Returns: Its task.
    private func take(_ step: GivenStep, in model: AppModel) -> Task<Void, Never> {
        switch step {
        case .key(let command):
            return model.start(command)
        case .click(let row, .openInWindow):
            // The first click of the two has chosen the row.
            let clicks: [Task<Void, Never>] = [model.startClick(row, .activate), model.startClick(row, .openInWindow)]
            return Task {
                for click in clicks {
                    await click.value
                }
            }
        case .click(let row, let action):
            return model.startClick(row, action)
        case .tab(let row):
            if let tab = model.tabs.tabs.first(where: { $0.reader.state.row?.id == row }) {
                model.tabs.activate(tab)
            } else {
                model.tabs.selectMailbox()
            }
            return Task {}
        case .emptyTrash, .emptyTrashQuestion:
            model.openRowMenu(.smartMailbox(.trash), at: .zero)
            return model.startRowMenu(model.rowMenuPress(.emptyTrash))
        case .undoSend, .undoReply:
            return model.start(.undo)
        }
    }

    /// Take three steps in quick succession and check what is gone.
    ///
    /// - Parameters:
    ///   - steps: The steps.
    ///   - place: Where.
    ///   - pace: How fast the core is.
    /// - Returns: Whether all of them could be taken.
    private func give(_ steps: [GivenStep], at place: Place, _ pace: Pace) async throws -> Bool {
        let (service, model) = try await makeApp(at: place, for: steps[0])
        let reading: HeldCall = HeldCall()
        var opening: Task<Void, Never>?
        if pace == .loading {
            service.threadOutgoingHook = { reading.wait() }
            opening = model.startClick(try XCTUnwrap(model.list.rows.dropFirst().first).id, .activate)
            try await QuickReplyFixtures.waitUntil { reading.isWaiting }
            service.threadOutgoingHook = nil
        }
        let before: [UInt64] = service.ids(in: 10)
        let isInSearch: Bool = model.list.isSearch
        var intended: IntendedMail = intention(in: model)
        var tasks: [Task<Void, Never>] = []
        var isComplete: Bool = true
        for (index, step) in steps.enumerated() {
            // Keys that do not reach the window are meant for what is over it.
            if case .key = step {} else if !isPossible(step, in: model) {
                isComplete = false
                break
            }
            var isAwaited: Bool = false
            if case .emptyTrashQuestion = step {
                isAwaited = true
            }
            if index == 0, pace == .slow, !isAwaited {
                service.callHold.holdNext()
            }
            intended.follow(step, isInSearch: isInSearch)
            if isPossible(step, in: model) {
                tasks.append(take(step, in: model))
            }
            if isAwaited {
                await tasks[0].value
                XCTAssertNotNil(model.deletionRequest(inMessageWindow: nil))
            } else if index == 0, pace == .slow {
                var isOver: Bool = false
                let first: Task<Void, Never> = tasks[0]
                tasks.append(Task {
                    await first.value
                    isOver = true
                })
                while !service.callHold.isHolding, !isOver {
                    try await Task.sleep(for: .microseconds(200))
                }
            }
        }
        if pace != .fast {
            try await Task.sleep(for: .milliseconds(3))
            service.callHold.cancel()
        }
        if let opening {
            reading.release()
            await opening.value
        }
        for task in tasks {
            await task.value
        }
        if isComplete {
            let name: String = "\(place), \(pace.rawValue): \(steps.map(\.description).joined(separator: ", "))"
            check(before, service, intended, name)
            XCTAssertNil(model.commandOrder.running, name)
        }
        return isComplete
    }

    /// Give every first step, every choice and every command that removes mail.
    ///
    /// - Parameter place: Where.
    private func giveAll(at place: Place) async throws {
        let removing: [MailCommand] = Self.comparesAll ? [.archive, .trash, .spam] : [.trash]
        var count: Int = 0
        for pace in Pace.allCases where pace != .loading || place != .tab {
            for first in firsts {
                for choice in choices(at: place) {
                    for last in removing where try await give([first, choice, .key(last)], at: place, pace) {
                        count += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(count, 150, "enough of them can be given")
    }

    /// In the Inbox.
    func testInTheInbox() async throws {
        try await giveAll(at: .inbox)
    }

    /// In search results.
    func testInSearchResults() async throws {
        try await giveAll(at: .search)
    }

    /// In a mail tab.
    func testInATab() async throws {
        try await giveAll(at: .tab)
    }
}
