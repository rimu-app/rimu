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
    ///   - scrolls: Whether the list scrolls from the start; one that fits its room may not.
    /// - Throws: When the view has no scroll view and should.
    init(
        _ view: some View, size: CGSize = CGSize(width: 800, height: 600), for test: XCTestCase, scrolls: Bool = true
    ) async throws {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host: NSHostingView = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity))
        host.sizingOptions = []
        window.contentView = host
        test.addTeardownBlock { @MainActor in window.close() }
        window.orderFrontRegardless()
        self.window = window
        self.host = host
        await settle()
        if scrolls {
            _ = try XCTUnwrap(Self.scrollView(in: host))
        }
    }

    /// The list's scroll view, looked up each time: a view may put in another one.
    private var list: NSScrollView { Self.scrollView(in: host) ?? NSScrollView() }

    /// The top of what the list shows.
    var top: CGFloat { list.contentView.bounds.minY }

    /// The bottom of what the list shows.
    var bottom: CGFloat { list.contentView.bounds.maxY }

    /// The height of everything in the list.
    var contentHeight: CGFloat { list.documentView?.frame.height ?? 0 }

    /// How far the list's lower edge is above the window's.
    var room: CGFloat { list.convert(list.bounds, to: nil).minY }

    /// Give the window another height.
    ///
    /// - Parameter height: The height.
    func resize(to height: CGFloat) async {
        window.setContentSize(NSSize(width: window.frame.width, height: height))
        await settle()
    }

    /// Scroll the list as the wheel does.
    ///
    /// - Parameter top: The new top.
    func scroll(to top: CGFloat) async {
        list.contentView.scroll(to: NSPoint(x: 0, y: top))
        await settle()
    }

    /// Let SwiftUI take in a change and lay the window out, with the work
    /// that waits for the main queue.
    ///
    /// - Parameter turns: How many times.
    func settle(turns: Int = 10) async {
        for _ in 0..<turns {
            try? await Task.sleep(for: .milliseconds(5))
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
