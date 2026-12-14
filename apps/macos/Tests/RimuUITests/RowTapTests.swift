import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// Clicks around a header row whose popover hangs below it: the popover's
/// button gets its click, a click on the popover is not a click on the row,
/// and the row's own click still works, on its content and in its gaps.
@MainActor
final class RowTapTests: XCTestCase {
    /// What the clicks did.
    @MainActor
    final class Log {
        /// Clicks the row's own action got.
        var rowTaps: Int = 0
        /// Clicks the hanging button got.
        var buttonTaps: Int = 0
    }

    /// A 300 × 240 window: a 40 pt row (a 100 pt block, then a gap) with
    /// its click, and a 120 × 60 panel hanging 50 below the row's top with
    /// an 80 × 30 button at its top-left, over a 200 pt body.
    ///
    /// - Parameter log: Receives the clicks.
    /// - Returns: The window, ordered in far outside every display.
    private func makeWindow(_ log: Log) -> NSWindow {
        let view: some View = VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.gray.frame(width: 100)
                Spacer(minLength: 0)
            }
                .frame(height: 40)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        Button("Go") { log.buttonTaps += 1 }
                            .buttonStyle(.plain)
                            .frame(width: 80, height: 30)
                            .contentShape(Rectangle())
                        Spacer(minLength: 0)
                    }
                    .frame(width: 120, height: 60, alignment: .topLeading)
                    .background(Color.blue)
                    .swallowsRowTap()
                    .offset(y: 50)
                }
                .onRowTap { log.rowTaps += 1 }
                .zIndex(1)
            Color.white.frame(height: 200)
        }
        .frame(width: 300, height: 240)
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 240), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        // SwiftUI takes clicks only in a window that is on screen; this one is far outside every display.
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return window
    }

    /// Click a point of the window.
    ///
    /// - Parameters:
    ///   - x: Points from the left edge.
    ///   - y: Points from the top edge.
    ///   - window: The window.
    private func click(x: CGFloat, y: CGFloat, in window: NSWindow) {
        let location: CGPoint = CGPoint(x: x, y: 240 - y)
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

    /// The button hanging below the row gets its click, and the row's action does not.
    func testAButtonHangingBelowTheRowGetsItsClick() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log)

        click(x: 40, y: 65, in: window)

        XCTAssertEqual(log.buttonTaps, 1)
        XCTAssertEqual(log.rowTaps, 0)
        close(window)
    }

    /// A click on the hanging panel beside its button is not a click on the row.
    func testAClickOnTheHangingPanelIsNotTheRows() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log)

        click(x: 100, y: 95, in: window)

        XCTAssertEqual(log.rowTaps, 0)
        XCTAssertEqual(log.buttonTaps, 0)
        close(window)
    }

    /// A click on the row's content runs the row's action.
    func testTheRowTakesAClickOnItsContent() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log)

        click(x: 50, y: 20, in: window)

        XCTAssertEqual(log.rowTaps, 1)
        XCTAssertEqual(log.buttonTaps, 0)
        close(window)
    }

    /// A click in a gap of the row runs the row's action too.
    func testTheRowTakesAClickInAGap() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log)

        click(x: 200, y: 20, in: window)

        XCTAssertEqual(log.rowTaps, 1)
        XCTAssertEqual(log.buttonTaps, 0)
        close(window)
    }

    /// A click on the body under the row does nothing here.
    func testAClickElsewhereDoesNothing() {
        let log: Log = Log()
        let window: NSWindow = makeWindow(log)

        click(x: 200, y: 150, in: window)

        XCTAssertEqual(log.rowTaps, 0)
        XCTAssertEqual(log.buttonTaps, 0)
        close(window)
    }
}
