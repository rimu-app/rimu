import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Real clicks on the sender row's "Remote content" button and its popover
/// (Figma "42 · Quieter remote content note"): the button opens the popover,
/// the popover's "Stop" hanging below the row gets its click, and neither
/// counts as a click on the row, which still takes its own.
@MainActor
final class RemoteContentButtonTests: XCTestCase {
    /// What the clicks did.
    @MainActor
    final class Log {
        /// Clicks the row's own action got.
        var rowTaps: Int = 0
        /// Clicks the shield button got.
        var toggles: Int = 0
        /// Clicks the popover's "Stop" got.
        var stops: Int = 0
    }

    /// The window's size.
    private static let size: CGSize = CGSize(width: 400, height: 300)

    /// A 400 × 300 window: a 40 pt row with its click, the button at its
    /// right edge (28 × 28, so 6 from the top), over a 260 pt body. Open,
    /// the popover's card starts 38 from the top and ends at the right edge.
    ///
    /// - Parameters:
    ///   - log: Receives the clicks.
    ///   - isOpen: Whether the popover is open.
    /// - Returns: The window, ordered in far outside every display.
    private func makeWindow(_ log: Log, isOpen: Bool) -> NSWindow {
        let note: RemoteContentNote = RemoteContentNote(
            remote: .alwaysForSender, hasRemoteContent: true, remoteImages: 14, trackers: 1, sender: "anna@example.com",
            trackerNames: ["Mailchimp"], blockedTrackers: [BlockedTracker(vendor: "Mailchimp", host: "list-manage.com")])
        let view: some View = VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                RemoteContentButton(
                    note: note, isOpen: isOpen, onToggle: { log.toggles += 1 }, onClose: {}, onStop: { log.stops += 1 })
            }
            .frame(height: 40)
            .onRowTap { log.rowTaps += 1 }
            .zIndex(1)
            Color.white.frame(height: 260)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        let window: NSWindow = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: Self.size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        // SwiftUI takes clicks only in a window that is on screen; this one is far outside every display.
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return window
    }

    /// Click a point of the window.
    ///
    /// - Parameters:
    ///   - x: Points from the left edge.
    ///   - y: Points from the top edge.
    ///   - window: The window.
    private func click(x: CGFloat, y: CGFloat, in window: NSWindow) {
        let location: CGPoint = CGPoint(x: x, y: Self.size.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event: NSEvent = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0)
            else {
                XCTFail("no event")
                return
            }
            window.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// Close the window a test made.
    ///
    /// - Parameter window: The window.
    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.close()
    }

    /// A click on the shield button opens the popover and is not a click on the row.
    func testTheButtonTakesItsClick() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log, isOpen: false)

        click(x: 386, y: 20, in: window)

        XCTAssertEqual(log.toggles, 1)
        XCTAssertEqual(log.rowTaps, 0)
        XCTAssertEqual(log.stops, 0)
        close(window)
    }

    /// "Stop", beside the sentence and below the row, gets its click.
    func testStopHangingBelowTheRowGetsItsClick() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log, isOpen: true)

        // The card's 6 pt padding and 24 pt heading end 68 from the top; the
        // 30 pt button is centred in the row under them, 16 from the right edge.
        click(x: 360, y: 86, in: window)

        XCTAssertEqual(log.stops, 1)
        XCTAssertEqual(log.rowTaps, 0)
        XCTAssertEqual(log.toggles, 0)
        close(window)
    }

    /// A click on the popover's sentence does nothing, and is not the row's.
    func testAClickOnThePopoverIsNotTheRows() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log, isOpen: true)

        click(x: 150, y: 86, in: window)

        XCTAssertEqual(log.stops, 0)
        XCTAssertEqual(log.rowTaps, 0)
        XCTAssertEqual(log.toggles, 0)
        close(window)
    }

    /// The row keeps its own click beside the button.
    func testTheRowStillTakesItsClick() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log, isOpen: true)

        click(x: 100, y: 20, in: window)

        XCTAssertEqual(log.rowTaps, 1)
        XCTAssertEqual(log.stops, 0)
        close(window)
    }
}
