import AppKit
import SwiftUI
import XCTest

/// A window far outside every display with a scrolling list in it.
@MainActor
struct ListWindow {
    /// The window.
    let window: NSWindow
    /// The view that holds the list.
    private let host: NSView

    /// Show a view and find its list. The window closes when the test ends.
    ///
    /// - Parameters:
    ///   - view: The view with the list.
    ///   - size: The window's size.
    ///   - test: The test.
    /// - Throws: When the view has no scroll view.
    init(_ view: some View, size: CGSize = CGSize(width: 800, height: 600), for test: XCTestCase) throws {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host: NSView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.contentView = host
        test.addTeardownBlock { @MainActor in window.close() }
        window.orderFrontRegardless()
        self.window = window
        self.host = host
        settle()
        _ = try XCTUnwrap(Self.scrollView(in: host))
    }

    /// The list's scroll view, looked up each time: a view may put in another one.
    private var list: NSScrollView { Self.scrollView(in: host) ?? NSScrollView() }

    /// The top of what the list shows.
    var top: CGFloat { list.contentView.bounds.minY }

    /// The bottom of what the list shows.
    var bottom: CGFloat { list.contentView.bounds.maxY }

    /// The height of everything in the list.
    var contentHeight: CGFloat { list.documentView?.frame.height ?? 0 }

    /// Scroll the list as the wheel does.
    ///
    /// - Parameter top: The new top.
    func scroll(to top: CGFloat) {
        list.contentView.scroll(to: NSPoint(x: 0, y: top))
        settle()
    }

    /// Let SwiftUI take in a change and lay the window out.
    ///
    /// - Parameter turns: How many turns of the run loop.
    func settle(turns: Int = 10) {
        for _ in 0..<turns {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            window.layoutIfNeeded()
        }
    }

    /// The first scroll view under a view.
    ///
    /// - Parameter view: The root.
    /// - Returns: The scroll view, if any.
    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView {
            return found
        }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
