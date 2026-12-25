import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// How a quit is answered while drafts are saved and waiting mail is sent.
@MainActor
final class QuitCoordinatorTests: XCTestCase {
    /// What the coordinator did at the end of a quit.
    private var ended: [String] = []
    /// How often the drafts were saved.
    private var prepared: Int = 0
    /// How often what the user has seen was noted.
    private var begun: Int = 0
    /// The steps after a save, in order.
    private var steps: [String] = []
    /// How often something turns out to be unsaved after the services stopped.
    private var lateEdits: Int = 0
    /// How many edits each draft got.
    private var revisions: [UUID: Int] = [:]
    /// The draft those edits are in.
    private let lateDraft: UUID = UUID()
    /// The editors the app stayed for.
    private var stayedFor: [UUID] = []
    /// How the saves end, one after another; saved once the list is empty.
    private var outcomes: [QuitPreparation] = []
    /// The answers to the questions, one after another; Cancel once the list is empty.
    private var answers: [QuitAnswer] = []
    /// The editors asked about.
    private var asked: [UUID] = []
    /// The editors each save left out.
    private var leftOut: [Set<UUID>] = []
    /// What to do while a question is open.
    private var whileAsked: (UUID) -> Void = { _ in }
    /// A question nobody answers until the quit does.
    private var open: CheckedContinuation<QuitAnswer, Never>?
    /// Whether questions stay open.
    private var holdsQuestions: Bool = false

    /// A coordinator that notes how it ends a quit.
    ///
    /// - Returns: The coordinator.
    private func makeCoordinator() -> QuitCoordinator {
        ended = []
        prepared = 0
        begun = 0
        steps = []
        stayedFor = []
        outcomes = []
        answers = []
        asked = []
        leftOut = []
        holdsQuestions = false
        revisions = [:]
        whileAsked = { _ in }
        lateEdits = 0
        return QuitCoordinator(
            allowTermination: { [weak self] in self?.ended.append("reply") }, quitAgain: { [weak self] in self?.ended.append("quit") })
    }

    /// What a draft holds after its edits so far.
    ///
    /// - Parameter editor: The draft's editor.
    /// - Returns: The version.
    private func version(_ editor: UUID) -> QuitVersion {
        QuitVersion(revision: revisions[editor] ?? 0, additions: 0, failedAdditions: 0, phase: .editing)
    }

    /// Work that takes a few turns, in the background too, and notes its steps.
    ///
    /// - Returns: The steps.
    private func work() -> QuitWork {
        QuitWork(
            begin: { [self] in begun += 1 },
            save: { [self] givenUp in
                leftOut.append(Set(givenUp.filter { $1 == version($0) }.keys))
                try? await Task.sleep(for: .milliseconds(20))
                await Task.detached { _ = usleep(10_000) }.value
                prepared += 1
                return outcomes.isEmpty ? .saved : outcomes.removeFirst()
            },
            version: { [self] in version($0) },
            ask: { [self] editor in
                asked.append(editor)
                whileAsked(editor)
                if holdsQuestions {
                    return await withCheckedContinuation { open = $0 }
                }
                return answers.isEmpty ? .cancel : answers.removeFirst()
            },
            showQuestion: { [self] in steps.append("show") },
            dropQuestion: { [self] in
                steps.append("drop")
                open?.resume(returning: .quitAnyway)
                open = nil
            },
            send: { [self] in steps.append("send") },
            stop: { [self] in steps.append("stop") },
            hasUnsaved: { [self] givenUp in
                guard givenUp[lateDraft] != version(lateDraft) else {
                    return false
                }
                lateEdits -= 1
                return lateEdits >= 0
            },
            resume: { [self] in steps.append("resume") },
            stay: { [self] in
                steps.append("stay")
                stayedFor = $0
            })
    }

    /// Run the main run loop in one mode until the quit has ended, for at most five seconds.
    ///
    /// - Parameter mode: The mode; AppKit waits for `.terminateLater`'s reply in `.modalPanel`.
    private func run(in mode: RunLoop.Mode) {
        // AppKit makes the modal panel mode a common one, which serves the main queue, with the application.
        _ = NSApplication.shared
        let end: Date = Date().addingTimeInterval(5)
        while ended.isEmpty, stayedFor.isEmpty, Date() < end {
            _ = RunLoop.main.run(mode: mode, before: Date().addingTimeInterval(0.05))
        }
    }

    /// A quit event with a reason, as the system sends it at logout.
    ///
    /// - Parameter reason: The reason, or `nil` for none.
    /// - Returns: The event.
    private func quitEvent(_ reason: Int?) -> NSAppleEventDescriptor {
        let event: NSAppleEventDescriptor = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
            targetDescriptor: NSAppleEventDescriptor.currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            event.setAttribute(NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(kAEQuitReason))
        }
        return event
    }

    /// Logout, restart and shutdown are told from an ordinary quit by the event's reason.
    func testReasons() {
        for reason in [kAELogOut, kAEReallyLogOut, kAEShutDown, kAERestart, kAEShowRestartDialog, kAEShowShutdownDialog] {
            XCTAssertEqual(QuitRequest(event: quitEvent(Int(reason))), .sessionEnds)
        }
        XCTAssertEqual(QuitRequest(event: nil), .ordinary, "⌘Q")
        XCTAssertEqual(QuitRequest(event: quitEvent(nil)), .ordinary, "Quit in the Dock")
        XCTAssertEqual(QuitRequest(event: quitEvent(Int(kAEQuitAll))), .ordinary)
        let other: NSAppleEventDescriptor = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        XCTAssertEqual(QuitRequest(event: other), .ordinary)
    }

    /// An ordinary quit is put off and asked for again once everything is saved; only then it goes through.
    func testAnOrdinaryQuitIsAskedAgain() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel, "pressed twice")
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
        XCTAssertEqual(prepared, 2, "before and after the mail is sent")
        XCTAssertEqual(steps, ["show", "send", "stop"])
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateNow)
    }

    /// The end of the session is never refused: it waits for the saves, which
    /// run in the mode AppKit waits in, and is let through.
    func testTheEndOfTheSessionWaits() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: false, work: work()), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(prepared, 2, "before and after the mail is sent")
        XCTAssertEqual(steps, ["send", "stop"])
    }

    /// Logging out while an ordinary quit still saves waits for the same saves.
    func testTheSessionEndsDuringAQuit() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: false, work: work()), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(prepared, 2, "before and after the mail is sent")
        XCTAssertEqual(steps, ["drop", "send", "stop"])
    }

    /// Behind a modal dialog main-actor work may stand still, so AppKit must not wait for it.
    func testAModalDialogIsNotWaitedBehind() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: true, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
    }

    /// With nothing to save (the core is not open) every quit goes through at once.
    func testNothingToPrepare() {
        for request in QuitRequest.allCases {
            XCTAssertEqual(makeCoordinator().answer(request, isModal: false, work: nil), .terminateNow)
        }
    }

    /// Cancel ends an ordinary quit that found a draft unsaved: nothing is sent or
    /// stopped, the draft is shown, and the next quit tries again and goes through.
    func testAnUnsavedDraftKeepsTheAppOpen() {
        let draft: UUID = UUID()
        for unsaved in [QuitPreparation.failed([draft]), .timedOut([draft])] {
            let quit: QuitCoordinator = makeCoordinator()
            outcomes = [unsaved]
            XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
            XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
            XCTAssertEqual(begun, 1, "at once, and not again for the same quit")
            steps = []
            run(in: .default)
            XCTAssertEqual(ended, [], "the app is not asked to quit")
            XCTAssertEqual(steps, ["stay"], "and nothing was sent or stopped")
            XCTAssertEqual(stayedFor, [draft])
            XCTAssertEqual(asked, [draft])

            stayedFor = []
            XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel, "it tries again")
            XCTAssertEqual(begun, 2)
            run(in: .default)
            XCTAssertEqual(ended, ["quit"])
            XCTAssertEqual(steps, ["stay", "send", "stop"])
            XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateNow)
        }
    }

    /// Quit Anyway quits without the draft, which the next save leaves out; each other one is asked about.
    func testQuitAnyway() {
        let first: UUID = UUID()
        let second: UUID = UUID()
        let quit: QuitCoordinator = makeCoordinator()
        outcomes = [.failed([first, second])]
        answers = [.quitAnyway, .quitAnyway]
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
        XCTAssertEqual(asked, [first, second], "one question at a time")
        XCTAssertEqual(leftOut, [[], [first, second], [first, second]])
        XCTAssertEqual(steps, ["send", "stop"])
    }

    /// Cancel at the second question keeps the app open for the draft it was about.
    func testQuitAnywayThenCancel() {
        let first: UUID = UUID()
        let second: UUID = UUID()
        let quit: QuitCoordinator = makeCoordinator()
        outcomes = [.failed([first, second])]
        answers = [.quitAnyway, .cancel]
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, [])
        XCTAssertEqual(stayedFor, [second])
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(leftOut.last, [], "the next quit gives nothing up")
    }

    /// What was typed while the question was open is not given up: it is
    /// saved, or asked about, and Cancel then shows that draft too.
    func testAnEditWhileAQuestionIsOpen() {
        let draft: UUID = UUID()
        for isSaved in [true, false] {
            let quit: QuitCoordinator = makeCoordinator()
            outcomes = isSaved ? [.failed([draft])] : [.failed([draft]), .failed([draft])]
            answers = [.quitAnyway]
            whileAsked = { [self] in revisions[$0] = 1 }
            XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
            run(in: .default)
            XCTAssertEqual(leftOut[1], [], "it is saved again")
            XCTAssertEqual(ended, isSaved ? ["quit"] : [])
            XCTAssertEqual(asked, isSaved ? [draft] : [draft, draft])
            XCTAssertEqual(stayedFor, isSaved ? [] : [draft])
        }
    }

    /// Try Again saves again: it asks once more while that fails, and goes on with the quit once it works.
    func testTryAgain() {
        let draft: UUID = UUID()
        let quit: QuitCoordinator = makeCoordinator()
        outcomes = [.failed([draft]), .timedOut([draft]), .saved]
        answers = [.tryAgain, .tryAgain]
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
        XCTAssertEqual(asked, [draft, draft])
        XCTAssertEqual(leftOut, [[], [], [], []])
        XCTAssertEqual(steps, ["send", "stop"])
    }

    /// A logout never waits for a question: the one that is open is answered, and none is asked after it.
    func testTheSessionEndsWhileAQuestionIsOpen() {
        let draft: UUID = UUID()
        let quit: QuitCoordinator = makeCoordinator()
        outcomes = [.failed([draft, UUID()]), .failed([draft])]
        holdsQuestions = true
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        let end: Date = Date().addingTimeInterval(5)
        while open == nil, Date() < end {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        XCTAssertEqual(steps, ["show"], "asked again, the question comes to the front")
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: false, work: work()), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(asked, [draft])
        XCTAssertEqual(steps, ["show", "drop", "send", "stop"])
    }

    /// What was typed while the mail was sent is saved too, or the app stays.
    func testAnEditWhileMailIsSentKeepsTheAppOpen() {
        let quit: QuitCoordinator = makeCoordinator()
        outcomes = [.saved, .failed([UUID()])]
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, [])
        XCTAssertEqual(steps, ["send", "stay"], "live updates go on")
    }

    /// What is written while the services stop is saved, as often as it
    /// takes, before the app is asked to quit.
    func testEditsWhileTheServicesStop() {
        let quit: QuitCoordinator = makeCoordinator()
        lateEdits = 2
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
        XCTAssertEqual(prepared, 4, "twice before the services stop, and once for each edit")
        XCTAssertEqual(steps, ["send", "stop"])
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateNow)
    }

    /// When that save fails an ordinary quit ends: the services start again and the next quit goes through.
    func testAnUnsavedEditWhileTheServicesStop() {
        let quit: QuitCoordinator = makeCoordinator()
        lateEdits = 1
        outcomes = [.saved, .saved, .failed([lateDraft])]
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, [])
        XCTAssertEqual(steps, ["send", "stop", "stay", "resume"])
        XCTAssertEqual(stayedFor, [lateDraft])

        stayedFor = []
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
    }

    /// The user can quit without such an edit too, and is asked once.
    func testQuittingWithoutAnEditMadeWhileTheServicesStop() {
        let quit: QuitCoordinator = makeCoordinator()
        lateEdits = 100
        outcomes = [.saved, .saved, .failed([lateDraft])]
        answers = [.quitAnyway]
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
        XCTAssertEqual(asked, [lateDraft])
        XCTAssertEqual(steps, ["send", "stop"])
    }

    /// The end of the session tries that save once and goes on without it.
    func testTheSessionEndsWithAnEditWhileTheServicesStop() {
        let quit: QuitCoordinator = makeCoordinator()
        lateEdits = 100
        outcomes = [.saved, .saved, .failed([lateDraft])]
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: false, work: work()), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(prepared, 3)
        XCTAssertEqual(steps, ["send", "stop"])
    }

    /// The end of the session goes on whatever is unsaved, also when it comes during an ordinary quit or behind a dialog.
    func testTheSessionEndsWithAnUnsavedDraft() {
        let unsaved: QuitPreparation = .failed([UUID()])
        let held: QuitCoordinator = makeCoordinator()
        outcomes = [unsaved, unsaved]
        XCTAssertEqual(held.answer(.sessionEnds, isModal: false, work: work()), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(asked, [], "nobody is asked")
        XCTAssertEqual(steps, ["send", "stop"])

        let during: QuitCoordinator = makeCoordinator()
        outcomes = [unsaved, unsaved]
        XCTAssertEqual(during.answer(.ordinary, isModal: false, work: work()), .terminateCancel)
        XCTAssertEqual(during.answer(.sessionEnds, isModal: false, work: work()), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])

        let modal: QuitCoordinator = makeCoordinator()
        outcomes = [unsaved, unsaved]
        XCTAssertEqual(modal.answer(.sessionEnds, isModal: true, work: work()), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
    }
}
