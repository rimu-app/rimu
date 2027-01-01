import AppKit
import XCTest

@testable import RimuUI

/// The view that keeps the line being typed in sight, in a plain scroll view:
/// a scroll by the user stays until there is a new reason to scroll.
@MainActor
final class RecipientScrollTests: XCTestCase {
    /// Rows 400 high in a scroll view 100 high, with the view to keep in
    /// sight at the bottom, in a window.
    ///
    /// - Returns: The scroll view and the view.
    private func makeRows() -> (scroll: NSScrollView, line: ScrollIntoViewView) {
        let rows: NSView = FlippedRows(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
        let line: ScrollIntoViewView = ScrollIntoViewView(frame: NSRect(x: 0, y: 380, width: 200, height: 20))
        let scroll: NSScrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        scroll.documentView = rows
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 200, height: 200), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(scroll)
        rows.addSubview(line)
        addTeardownBlock { @MainActor in window.close() }
        return (scroll, line)
    }

    /// Let the queued scrolling happen.
    private func runQueue() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
    }

    /// How far the rows are scrolled.
    ///
    /// - Parameter scroll: The scroll view.
    /// - Returns: The distance from the top.
    private func offset(_ scroll: NSScrollView) -> CGFloat {
        scroll.contentView.bounds.minY
    }

    /// Each new reason scrolls to the line, and so does another height.
    func testANewReasonAndAnotherHeightScroll() async {
        let (scroll, line): (NSScrollView, ScrollIntoViewView) = makeRows()
        line.reason = "a"
        await runQueue()
        XCTAssertEqual(offset(scroll), 300)
        scroll.setFrameSize(NSSize(width: 200, height: 60))
        await runQueue()
        XCTAssertEqual(offset(scroll), 340)
        line.reason = nil
        scroll.contentView.scroll(to: .zero)
        scroll.setFrameSize(NSSize(width: 200, height: 80))
        await runQueue()
        XCTAssertEqual(offset(scroll), 0, "nothing to keep in sight")
    }

    /// Scrolling that was queued before the user scrolled does not take them back.
    func testAQueuedScrollGivesWayToTheUser() async throws {
        let (scroll, line): (NSScrollView, ScrollIntoViewView) = makeRows()
        line.reason = "a"
        await runQueue()
        line.reason = "b"
        try scroll.scrollToTopAsUser()
        XCTAssertEqual(offset(scroll), 0)
        await runQueue()
        XCTAssertEqual(offset(scroll), 0)
    }

    /// Another height leaves the rows where the user scrolled; the next edit or focus does not.
    func testAUserScrollLastsUntilTheNextReason() async throws {
        let (scroll, line): (NSScrollView, ScrollIntoViewView) = makeRows()
        line.reason = "a"
        await runQueue()
        try scroll.scrollToTopAsUser()
        scroll.setFrameSize(NSSize(width: 200, height: 60))
        await runQueue()
        XCTAssertEqual(offset(scroll), 0)
        line.reason = "b"
        await runQueue()
        XCTAssertEqual(offset(scroll), 340)
        scroll.setFrameSize(NSSize(width: 200, height: 50))
        await runQueue()
        XCTAssertEqual(offset(scroll), 350, "and the line is kept in sight again")
    }
}

/// Rows counted from the top, as SwiftUI's are.
private final class FlippedRows: NSView {
    /// From the top.
    override var isFlipped: Bool { true }
}

extension NSScrollView {
    /// Scroll to the top with the events of a trackpad.
    ///
    /// - Throws: When the event cannot be made.
    @MainActor
    func scrollToTopAsUser() throws {
        let event: CGEvent = try XCTUnwrap(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 2000, wheel2: 0, wheel3: 0))
        scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    }
}
