import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import RimuUI

/// The pinned header over a real reading pane with a long conversation:
/// which message its Reply button answers once `n` or `p` moved, and that
/// the wheel over it scrolls the conversation while its buttons get their clicks.
@MainActor
final class PinnedHeaderPaneTests: XCTestCase {
    /// The hosted pane's size.
    private let size: CGSize = CGSize(width: 700, height: 600)

    /// A hosted reading pane.
    @MainActor
    private struct Pane {
        /// The model.
        let model: AppModel
        /// The window, far outside every display unless a test moves it.
        let window: NSWindow
        /// The pane's scroll view.
        let scrollView: NSScrollView

        /// How far the conversation is scrolled.
        var offset: CGFloat { scrollView.contentView.bounds.minY }
    }

    /// Host the pane with four expanded messages, each taller than the pane
    /// (4 is the oldest, 1 the newest), and wait for their bodies.
    ///
    /// - Returns: The pane, scrolled to the top.
    private func makePane() async throws -> Pane {
        _ = NSApplication.shared
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let ids: [UInt64] = [1, 2, 3, 4]
        service.addMessages(ids, to: 10)
        service.setThread(ids, threadId: 100)
        for id in ids {
            service.setDocument(
                "<!DOCTYPE html><html><head></head><body style='margin:0'><div style='height:1000px'>Body \(id)</div></body></html>",
                for: id)
        }
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        XCTAssertEqual(model.reader.visibleMessages.filter(\.isExpanded).map(\.id), [4, 3, 2, 1])

        let window: NSWindow = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: ReadingPaneView(model: model, reader: model.reader).frame(width: size.width, height: size.height))
        // SwiftUI takes events only in a window that is on screen; this one is far outside every display.
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.close()
        }
        try await wait(for: "the bodies") {
            (Self.scrollView(of: window)?.documentView?.frame.height ?? 0) > 4000
        }
        return Pane(model: model, window: window, scrollView: try XCTUnwrap(Self.scrollView(of: window)))
    }

    /// The scroll view around the message bodies.
    ///
    /// - Parameter window: The pane's window.
    /// - Returns: The scroll view, or `nil` before a body is there.
    private static func scrollView(of window: NSWindow) -> NSScrollView? {
        var views: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = views.popLast() {
            if view is WKWebView {
                return view.enclosingScrollView
            }
            views += view.subviews
        }
        return nil
    }

    /// Wait for a condition, up to ten seconds.
    ///
    /// - Parameters:
    ///   - what: What is waited for, for the failure.
    ///   - condition: The condition.
    private func wait(for what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "waited for \(what)")
    }

    /// Move the focus with a command and wait until the pane stands still.
    ///
    /// - Parameters:
    ///   - command: The command of `n`, `p`, `Shift+N` or `Shift+P`.
    ///   - id: The message it goes to.
    ///   - pane: The pane.
    private func move(_ command: MailCommand, to id: UInt64, in pane: Pane) async throws {
        pane.model.start(command)
        try await wait(for: "the focus on message \(id)") { pane.model.reader.focusedID == id }
        var last: CGFloat = -1
        var still: Int = 0
        try await wait(for: "the pane to stand still") {
            still = pane.offset == last ? still + 1 : 0
            last = pane.offset
            return still >= 15
        }
    }

    /// Scroll the conversation.
    ///
    /// - Parameters:
    ///   - offset: How far.
    ///   - pane: The pane.
    private func scroll(to offset: CGFloat, in pane: Pane) async throws {
        pane.scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        pane.scrollView.reflectScrolledClipView(pane.scrollView.contentView)
        try await Task.sleep(for: .milliseconds(200))
    }

    /// The middle of the row's Reply button: left of the clock lie Archive,
    /// Trash and Spam (28 wide, 2 apart), then the divider (1 wide, 10 from
    /// both sides) and Reply (28 wide).
    ///
    /// - Parameter pane: The pane, with the pinned header showing.
    /// - Returns: The point, from the window's top left.
    private func replyButton(in pane: Pane) throws -> CGPoint {
        let clock: CGRect = try XCTUnwrap(pane.model.snoozeButtonFrame)
        XCTAssertEqual(clock.midY, PinnedHeader.height / 2, accuracy: 1, "the pinned header shows")
        return CGPoint(x: clock.minX - 3 * 30 - 21 - 14, y: clock.midY)
    }

    /// Send an event the way the app gets one, through its event queue.
    ///
    /// - Parameters:
    ///   - event: The event.
    ///   - mask: Its kind.
    private func deliver(_ event: NSEvent, _ mask: NSEvent.EventTypeMask) throws {
        NSApp.postEvent(event, atStart: true)
        NSApp.sendEvent(
            try XCTUnwrap(
                NSApp.nextEvent(matching: mask, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)))
    }

    /// Click a point of the pane.
    ///
    /// - Parameters:
    ///   - point: The point, from the window's top left.
    ///   - pane: The pane.
    private func click(_ point: CGPoint, in pane: Pane) throws {
        for (type, mask) in [
            (NSEvent.EventType.leftMouseDown, NSEvent.EventTypeMask.leftMouseDown), (.leftMouseUp, .leftMouseUp),
        ] {
            try deliver(
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: point.x, y: size.height - point.y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pane.window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)),
                mask)
        }
    }

    /// Put the window on a display, fully transparent and out of the
    /// pointer's way: a scroll view does not scroll outside every display,
    /// nor on one that is off. The test is skipped then.
    ///
    /// - Parameter window: The pane's window.
    private func showUnseen(_ window: NSWindow) throws {
        guard let screen: NSScreen = NSScreen.screens.first else {
            throw XCTSkip("a scroll view scrolls only on a display")
        }
        // The first screen is the main display.
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else {
            throw XCTSkip("the display is off or asleep, and a scroll view does not scroll on it")
        }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(screen.visibleFrame.origin)
    }

    /// Turn the wheel over a point of the pane, 120 points down.
    ///
    /// A made event has no place in a window. The function that gives it one
    /// is not public; the test is skipped where it is gone.
    ///
    /// - Parameters:
    ///   - point: The point, from the window's top left.
    ///   - pane: The pane.
    private func turnWheel(over point: CGPoint, in pane: Pane) async throws {
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let everyLibrary: UnsafeMutableRawPointer? = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol: UnsafeMutableRawPointer = dlsym(everyLibrary, "CGEventSetWindowLocation") else {
            throw XCTSkip("this system does not let a test place a scroll event in a window")
        }
        let setWindowLocation: SetWindowLocation = unsafeBitCast(symbol, to: SetWindowLocation.self)
        for _ in 0..<3 {
            let event: CGEvent = try XCTUnwrap(
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
            // The event's window (51, not public), the one under the pointer and the one that takes the event.
            for field: UInt32 in [51, 91, 92] {
                event.setIntegerValueField(try XCTUnwrap(CGEventField(rawValue: field)), value: Int64(pane.window.windowNumber))
            }
            setWindowLocation(event, point)
            let scroll: NSEvent = try XCTUnwrap(NSEvent(cgEvent: event))
            XCTAssertEqual(scroll.locationInWindow, CGPoint(x: point.x, y: size.height - point.y))
            try deliver(scroll, .scrollWheel)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(200))
    }

    /// `n` stops a message 12 below the row: the row's Reply answers that
    /// message, not the one before it.
    func testReplyAnswersTheMessageNWentTo() async throws {
        let pane: Pane = try await makePane()
        try await move(.firstInThread, to: 4, in: pane)
        try await move(.nextInThread, to: 3, in: pane)

        try click(try replyButton(in: pane), in: pane)

        try await wait(for: "the quick reply") { pane.model.reader.quickReply?.isOpen == true }
        XCTAssertEqual(pane.model.reader.quickReply?.targetID, 3)
    }

    /// The same for `p`.
    func testReplyAnswersTheMessagePWentTo() async throws {
        let pane: Pane = try await makePane()
        try await move(.lastInThread, to: 1, in: pane)
        try await move(.previousInThread, to: 2, in: pane)

        try click(try replyButton(in: pane), in: pane)

        try await wait(for: "the quick reply") { pane.model.reader.quickReply?.isOpen == true }
        XCTAssertEqual(pane.model.reader.quickReply?.targetID, 2)
    }

    /// The wheel over the row, on its text and on a button, scrolls the
    /// conversation as it does over the mail; a click after it is still the button's.
    func testTheWheelOverTheRowScrollsAndItsButtonsGetTheirClicks() async throws {
        let pane: Pane = try await makePane()
        try showUnseen(pane.window)
        try await scroll(to: 300, in: pane)
        let reply: CGPoint = try replyButton(in: pane)

        for (place, point) in [
            ("the mail", CGPoint(x: 300, y: 400)), ("the row's text", CGPoint(x: 150, y: reply.y)), ("Reply", reply),
        ] {
            try await scroll(to: 300, in: pane)
            try await turnWheel(over: point, in: pane)
            XCTAssertEqual(pane.offset, 420, accuracy: 1, "the wheel over \(place)")
        }

        try click(reply, in: pane)
        try await wait(for: "the quick reply") { pane.model.reader.quickReply?.isOpen == true }
        XCTAssertEqual(pane.model.reader.quickReply?.targetID, 4)
    }
}
