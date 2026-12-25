import AppKit
import Carbon
import XCTest

@testable import RimuUI

/// How a quit is answered while drafts are saved and waiting mail is sent.
@MainActor
final class QuitCoordinatorTests: XCTestCase {
    /// What the coordinator did at the end of a quit.
    private var ended: [String] = []
    /// Whether the saves ran.
    private var prepared: Int = 0

    /// A coordinator that notes how it ends a quit.
    ///
    /// - Returns: The coordinator.
    private func makeCoordinator() -> QuitCoordinator {
        ended = []
        prepared = 0
        return QuitCoordinator(
            allowTermination: { [weak self] in self?.ended.append("reply") }, quitAgain: { [weak self] in self?.ended.append("quit") })
    }

    /// Saves that take a few turns, in the background too.
    private func prepare() async {
        try? await Task.sleep(for: .milliseconds(20))
        await Task.detached { _ = usleep(10_000) }.value
        prepared += 1
    }

    /// Run the main run loop in one mode until the quit has ended, for at most five seconds.
    ///
    /// - Parameter mode: The mode; AppKit waits for `.terminateLater`'s reply in `.modalPanel`.
    private func run(in mode: RunLoop.Mode) {
        // AppKit makes the modal panel mode a common one, which serves the main queue, with the application.
        _ = NSApplication.shared
        let end: Date = Date().addingTimeInterval(5)
        while ended.isEmpty, Date() < end {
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
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, prepare: prepare), .terminateCancel)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, prepare: prepare), .terminateCancel, "pressed twice")
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
        XCTAssertEqual(prepared, 1)
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, prepare: prepare), .terminateNow)
    }

    /// The end of the session is never refused: it waits for the saves, which
    /// run in the mode AppKit waits in, and is let through.
    func testTheEndOfTheSessionWaits() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: false, prepare: prepare), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(prepared, 1)
    }

    /// Logging out while an ordinary quit still saves waits for the same saves.
    func testTheSessionEndsDuringAQuit() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.ordinary, isModal: false, prepare: prepare), .terminateCancel)
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: false, prepare: prepare), .terminateLater)
        run(in: .modalPanel)
        XCTAssertEqual(ended, ["reply"])
        XCTAssertEqual(prepared, 1)
    }

    /// Behind a modal dialog main-actor work may stand still, so AppKit must not wait for it.
    func testAModalDialogIsNotWaitedBehind() {
        let quit: QuitCoordinator = makeCoordinator()
        XCTAssertEqual(quit.answer(.sessionEnds, isModal: true, prepare: prepare), .terminateCancel)
        run(in: .default)
        XCTAssertEqual(ended, ["quit"])
    }

    /// With nothing to save (the core is not open) every quit goes through at once.
    func testNothingToPrepare() {
        for request in QuitRequest.allCases {
            XCTAssertEqual(makeCoordinator().answer(request, isModal: false, prepare: nil), .terminateNow)
        }
    }
}
