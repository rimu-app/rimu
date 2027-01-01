import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Two commands given at once come to the same as one after the other, for
/// every two of them. Where they do not, on purpose, the reason is here (`Exception`).
/// The mail that goes is also compared with what was seen and chosen at
/// each press (`IntendedMail`): the app can be wrong at both speeds.
@MainActor
class CommandPairTestCase: XCTestCase {
    /// How the first command goes, and what comes between the two.
    enum Course: CaseIterable {
        /// The core answers at once.
        case fast
        /// The second is given while the core is still at the first one.
        case slow
        /// The core refuses.
        case failing
        /// A row is clicked right after the first.
        case click
    }

    /// Where the commands are given.
    enum Place: CaseIterable {
        /// The Inbox, with its first conversation open.
        case inbox
        /// The results of a search, with the first open.
        case search
        /// A mail tab over the Inbox.
        case tab
    }

    /// Why two commands given at once may come to something else.
    enum Exception: CaseIterable {
        /// The list was about to be replaced when a row of the old one was
        /// clicked: the click goes with that list.
        case clickInAListThatGoes
        /// Undo gives up a Select All that still reads the list.
        case undoOfSelectAll
        /// The message about a failed star or mark comes after the step,
        /// which waits for neither, and so stays on screen.
        case lateReason
        /// Search results read again list what has left its mailbox; whether
        /// that is before or after it leaves is up to Sync and Undo.
        case resultsReadAgain
        /// Two print jobs are laid out side by side.
        case printJobs
        /// A conversation marked unread while it is read opens on its first message.
        case markWhileOpening
        /// A step waits for no mark: the conversation it comes to is read
        /// by then, and is marked unread after that.
        case stepToWhatIsBeingMarked
        /// Copying as Markdown waits for no command and none waits for it:
        /// the bar tells of the one that is done last.
        case copyInItsOwnTime

        /// Whether it occurs in every run; the others depend on which is done first.
        var isCertain: Bool {
            switch self {
            case .clickInAListThatGoes, .undoOfSelectAll:
                return true
            case .lateReason, .resultsReadAgain, .printJobs, .markWhileOpening, .stepToWhatIsBeingMarked,
                .copyInItsOwnTime:
                return false
            }
        }

        /// Whether it explains a difference.
        ///
        /// - Parameters:
        ///   - first: The first command.
        ///   - second: The second.
        ///   - place: Where they were given.
        ///   - course: How it went.
        ///   - line: What differs (`CommandOrderFixtures.state`).
        /// - Returns: `false` for a mistake of the app.
        func explains(
            _ first: MailCommand, _ second: MailCommand, at place: Place, _ course: Course, _ line: String
        ) -> Bool {
            let marks: [MailCommand] = [.toggleStar, .markRead, .markUnread, .toggleRead]
            switch self {
            case .clickInAListThatGoes:
                let replacing: [MailCommand] = [.goToInbox, .clearSearch, .filterUnread, .filterStarred, .filterAttachments]
                return course == .click && place != .tab && replacing.contains(first)
            case .undoOfSelectAll:
                return first == .selectAll && second == .undo && line.hasPrefix("selection")
            case .lateReason:
                return course == .failing && marks.contains(first) && line.hasPrefix("notice")
            case .resultsReadAgain:
                let reading: [MailCommand] = [.sync, .undo]
                return place == .search && line.hasPrefix("list") && (reading.contains(first) || reading.contains(second))
            case .printJobs:
                let printing: [MailCommand] = [.print, .printConversation]
                return printing.contains(first) && printing.contains(second) && line.hasPrefix("printed")
            case .markWhileOpening:
                let opening: [MailCommand] = [.openInNewTab, .openConversation]
                return opening.contains(first) && marks.contains(second) && line.hasPrefix("open")
            case .stepToWhatIsBeingMarked:
                return marks.contains(first) && [.next, .previous].contains(second) && line.hasPrefix("message")
            case .copyInItsOwnTime:
                let copying: [MailCommand] = [.copyMessageMarkdown, .copyConversationMarkdown]
                return (copying.contains(first) || copying.contains(second)) && line.hasPrefix("bar")
            }
        }
    }

    /// What became of two commands.
    private struct Result {
        /// What they left behind.
        let state: [String]
        /// Whether the second had to wait for the first.
        var hasWaited: Bool = false
    }

    /// The app at a place: a conversation of three messages, two single
    /// ones, one of them starred just now, and an earlier Archive to undo.
    ///
    /// - Parameters:
    ///   - place: The place.
    ///   - desk: What records the printing and saving.
    /// - Returns: The fake and the app.
    func makeApp(at place: Place, desk: RecordingDesk) async throws -> (FakeMailService, AppModel) {
        let (service, model) = await CommandOrderFixtures.makeApp(desk: desk)
        service.addMailbox(id: 13, accountID: 1, name: "Spam", kind: .junk)
        service.addMessages([1, 2, 3, 4], to: 10, read: true)
        for id: UInt64 in 1...4 {
            CommandOrderFixtures.makePrintable(id, in: service)
        }
        service.setThread([1, 2, 7], threadId: 100)
        await model.refreshLive()
        await model.open(3)
        await model.start(.archive).value
        await model.open(9)
        await model.start(.toggleStar).value
        switch place {
        case .inbox:
            break
        case .search:
            service.setSearchHits("plan", [8, 9, 4])
            await model.applySearch("plan")
        case .tab:
            await model.openInNewTab(8)
            return (service, model)
        }
        await model.open(try XCTUnwrap(model.list.rows.first).id)
        return (service, model)
    }

    /// What somebody means who looks at the app now.
    ///
    /// - Parameter model: The app.
    /// - Returns: The start of what they do.
    func intention(in model: AppModel) -> IntendedMail {
        IntendedMail(
            rows: model.list.rows.map(\.id), cursor: model.list.selectedID,
            // All are read, 9 has a star, and none has an attachment.
            lists: [.goToInbox: [7, 8, 9, 4], .filterStarred: [9]],
            conversations: model.list.isSearch ? [:] : [7: [1, 2, 7]],
            tabs: model.tabs.tabs.compactMap(\.reader.state.row?.id), front: model.tabs.active?.reader.state.row?.id)
    }

    /// Check the mail that is gone from the Inbox.
    ///
    /// - Parameters:
    ///   - before: What was there.
    ///   - service: The fake.
    ///   - intended: What was meant.
    ///   - name: What was done.
    ///   - isRefused: Whether the core moved nothing.
    func check(
        _ before: [UInt64], _ service: FakeMailService, _ intended: IntendedMail, _ name: String, isRefused: Bool = false
    ) {
        let gone: Set<UInt64> = Set(before).subtracting(service.ids(in: 10))
        let extra: [UInt64] = gone.subtracting(intended.gone).subtracting(intended.perhapsGone).sorted()
        XCTAssertEqual(extra, [], "gone, but not meant: \(name)")
        if !isRefused {
            XCTAssertEqual(intended.gone.subtracting(gone).sorted(), [], "meant to go, but left: \(name)")
        }
    }

    /// Click somewhere else: a row, or the mailbox tab while a mail tab is in front of it.
    /// A row is clicked where it can be seen: a tab that the first command
    /// brought in front of the list by now is left before that.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - place: Where the commands are given.
    /// - Returns: The click's task.
    private func click(in model: AppModel, at place: Place) -> Task<Void, Never> {
        switch place {
        case .inbox, .search:
            if model.tabs.active != nil {
                model.tabs.selectMailbox()
            }
            return model.startClick(4, .activate)
        case .tab:
            model.tabs.selectMailbox()
            return Task {}
        }
    }

    /// Make the core refuse what changes mail or reads a list.
    ///
    /// - Parameter service: The fake.
    private func refuse(_ service: FakeMailService) {
        let error: RimuError = RimuError.Storage(message: "no such table")
        service.failActions(with: error)
        service.failUndo(error)
        service.failList(with: error)
        service.failSearch(with: error)
        service.snoozeError = error
    }

    /// Give two commands one after the other.
    ///
    /// - Parameters:
    ///   - first: The first.
    ///   - second: The second.
    ///   - place: Where.
    ///   - course: How it goes.
    ///   - waits: Whether the second waits for the first when both are given
    ///     at once: it is dropped then when that fails.
    /// - Returns: What became of them.
    private func inOrder(
        _ first: MailCommand, _ second: MailCommand, at place: Place, _ course: Course, waits: Bool
    ) async throws -> Result {
        let desk: RecordingDesk = RecordingDesk()
        let (service, model) = try await makeApp(at: place, desk: desk)
        if course == .failing {
            refuse(service)
        }
        await model.start(first).value
        if course == .click {
            await click(in: model, at: place).value
        }
        let hasFailed: Bool = course == .failing && (model.notice != nil || model.list.loadError != nil)
        guard !model.suspendsWindowShortcuts, !(hasFailed && waits) else {
            return Result(state: CommandOrderFixtures.state(service, model, desk))
        }
        await model.start(second).value
        return Result(state: CommandOrderFixtures.state(service, model, desk))
    }

    /// Give two commands at once.
    ///
    /// - Parameters:
    ///   - first: The first.
    ///   - second: The second.
    ///   - place: Where.
    ///   - course: How it goes.
    /// - Returns: What became of them; `nil` when the second does not reach the window.
    private func atOnce(
        _ first: MailCommand, _ second: MailCommand, at place: Place, _ course: Course
    ) async throws -> Result? {
        let desk: RecordingDesk = RecordingDesk()
        let (service, model) = try await makeApp(at: place, desk: desk)
        let before: [UInt64] = service.ids(in: 10)
        let isInSearch: Bool = model.list.isSearch
        var intended: IntendedMail = intention(in: model)
        intended.follow(.key(first), isInSearch: isInSearch)
        if course == .click {
            intended.follow(place == .tab ? .tab(nil) : .click(4, .activate), isInSearch: isInSearch)
        }
        let name: String = "\(place), \(course): \(first), \(second)"
        var tasks: [Task<Void, Never>] = []
        switch course {
        case .fast:
            tasks = [model.start(first)]
        case .slow:
            service.callHold.holdNext()
            let task: Task<Void, Never> = model.start(first)
            var isOver: Bool = false
            let watching: Task<Void, Never> = Task {
                await task.value
                isOver = true
            }
            tasks = [task, watching]
            while !service.callHold.isHolding, !isOver {
                try await Task.sleep(for: .microseconds(200))
            }
        case .failing:
            refuse(service)
            tasks = [model.start(first)]
        case .click:
            tasks = [model.start(first), click(in: model, at: place)]
        }
        guard !model.suspendsWindowShortcuts else {
            service.callHold.cancel()
            for task in tasks {
                await task.value
            }
            check(before, service, intended, name, isRefused: course == .failing)
            return nil
        }
        intended.follow(.key(second), isInSearch: isInSearch)
        let hasWaited: Bool = model.mustWait(second, in: model.commandOrder)
        tasks.append(model.start(second))
        if course == .slow {
            try await Task.sleep(for: .milliseconds(3))
            service.callHold.cancel()
        }
        for task in tasks {
            await task.value
        }
        check(before, service, intended, name, isRefused: course == .failing)
        return Result(state: CommandOrderFixtures.state(service, model, desk), hasWaited: hasWaited)
    }

    /// Whether commands with a twin are given too, which takes three times as long: `RIMU_ALL_PAIRS=1`.
    static let comparesAll: Bool = ProcessInfo.processInfo.environment["RIMU_ALL_PAIRS"] == "1"

    /// A command that begins, waits and ends as this one does.
    ///
    /// - Parameter command: The command.
    /// - Returns: `nil` for one that is always given here.
    static func twin(of command: MailCommand) -> MailCommand? {
        switch command {
        case .spam:
            return .trash
        case .markRead, .toggleRead:
            return .markUnread
        case .replyAll, .forward:
            return .reply
        case .nextInThread, .lastInThread:
            return .previousInThread
        case .extendSelectionUp:
            return .extendSelectionDown
        case .printConversation, .copyMessageMarkdown, .copyConversationMarkdown:
            return .print
        case .showRawMessage, .saveMessage, .saveAllAttachments:
            return .showHeaders
        case .filterStarred, .filterAttachments:
            return .filterUnread
        case .findNextMatch, .findPreviousMatch:
            return .findInMessage
        case .showActivity, .focusSearch:
            return .sync
        case .next, .previous, .archive, .trash, .snooze, .move, .label, .toggleStar, .markUnread, .clearSearch, .undo,
            .sync, .compose, .reply, .previousInThread, .firstInThread, .openCommandPalette, .addAccount, .openInNewTab,
            .openInNewWindow, .closeTab, .openConversation, .goToInbox, .toggleSelection, .extendSelectionDown, .selectAll,
            .print, .saveSearch, .showHeaders, .filterUnread, .findInMessage:
            return nil
        }
    }

    /// Compare every two commands.
    ///
    /// - Parameters:
    ///   - place: Where they are given.
    ///   - course: How it goes.
    /// - Returns: The exceptions met.
    @discardableResult
    func compare(at place: Place, _ course: Course) async throws -> Set<Exception> {
        let commands: [MailCommand] = MailCommand.allCases.filter { command in
            command != .addAccount && (Self.comparesAll || Self.twin(of: command) == nil)
        }
        var met: Set<Exception> = []
        for first in commands {
            for second in commands {
                guard let together = try await atOnce(first, second, at: place, course) else {
                    continue
                }
                let ordered: Result = try await inOrder(
                    first, second, at: place, course, waits: together.hasWaited)
                for (expected, found) in zip(ordered.state, together.state) where expected != found {
                    let exceptions: [Exception] = Exception.allCases.filter {
                        $0.explains(first, second, at: place, course, found)
                    }
                    met.formUnion(exceptions)
                    if exceptions.isEmpty {
                        XCTFail("\(place), \(course): \(first), \(second): \(found) instead of \(expected)")
                    }
                }
            }
        }
        return met
    }
}

/// In the Inbox.
@MainActor
final class CommandPairInboxTests: CommandPairTestCase {
    /// The core answers at once.
    func testAtOnce() async throws {
        let met: Set<Exception> = try await compare(at: .inbox, .fast)
        XCTAssertEqual(met.filter(\.isCertain), [.undoOfSelectAll])
    }

    /// The first command takes its time.
    func testWhileTheFirstIsUnderWay() async throws {
        try await compare(at: .inbox, .slow)
    }

    /// The first command fails.
    func testAfterAFailure() async throws {
        try await compare(at: .inbox, .failing)
    }

    /// Something is clicked between the two.
    func testWithAClickBetween() async throws {
        let met: Set<Exception> = try await compare(at: .inbox, .click)
        XCTAssertTrue(met.contains(.clickInAListThatGoes))
    }
}

/// In search results.
@MainActor
final class CommandPairSearchTests: CommandPairTestCase {
    /// The core answers at once.
    func testAtOnce() async throws {
        let met: Set<Exception> = try await compare(at: .search, .fast)
        XCTAssertEqual(met.filter(\.isCertain), [.undoOfSelectAll])
    }

    /// The first command takes its time.
    func testWhileTheFirstIsUnderWay() async throws {
        try await compare(at: .search, .slow)
    }

    /// The first command fails.
    func testAfterAFailure() async throws {
        try await compare(at: .search, .failing)
    }

    /// Something is clicked between the two.
    func testWithAClickBetween() async throws {
        let met: Set<Exception> = try await compare(at: .search, .click)
        XCTAssertTrue(met.contains(.clickInAListThatGoes))
    }
}

/// In a mail tab.
@MainActor
final class CommandPairTabTests: CommandPairTestCase {
    /// The core answers at once.
    func testAtOnce() async throws {
        let met: Set<Exception> = try await compare(at: .tab, .fast)
        XCTAssertEqual(met.filter(\.isCertain), [])
    }

    /// The first command takes its time.
    func testWhileTheFirstIsUnderWay() async throws {
        try await compare(at: .tab, .slow)
    }

    /// The first command fails.
    func testAfterAFailure() async throws {
        try await compare(at: .tab, .failing)
    }

    /// Something is clicked between the two.
    func testWithAClickBetween() async throws {
        let met: Set<Exception> = try await compare(at: .tab, .click)
        XCTAssertFalse(met.contains(.clickInAListThatGoes))
    }
}
