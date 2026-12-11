import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// What the list shows in the animation test: the banner or nothing.
@MainActor
@Observable
private final class BannerSwitch {
    /// Whether the indeterminate banner is in the list.
    var isShown: Bool = true
}

/// The banner on top of a lazy list, as in the message list.
private struct BannerList: View {
    /// Whether the banner shows.
    let state: BannerSwitch

    /// A scrolling lazy stack with the banner and some rows.
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if state.isShown {
                    FirstSyncBanner(
                        progress: CombinedSyncProgress(phase: .running, done: nil, total: nil))
                }
                ForEach(0..<100, id: \.self) { index in
                    Text("Row \(index)").frame(height: 30)
                }
            }
        }
        .frame(width: 400, height: 400)
    }
}

/// The sliding bar of the download banner must stop with the banner: a lazy
/// stack keeps a removed child's views for a while, and an animation that
/// repeats forever inside them kept redrawing the window on every frame.
@MainActor
final class FirstSyncBannerAnimationTests: XCTestCase {
    /// CPU time over which a window that animates on every frame is told
    /// from an idle one: the leak used about 0.2 s of CPU in 2 s here, an
    /// idle window a few milliseconds.
    private static let idleLimit: TimeInterval = 0.06

    /// The CPU time this process has used, in seconds.
    ///
    /// - Returns: User and system time of all threads.
    private static func processCPUTime() -> TimeInterval {
        var time: timespec = timespec()
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time)
        return TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000
    }

    /// Let the main run loop work for a while.
    ///
    /// - Parameter seconds: How long.
    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Put the banner list in a window on screen.
    ///
    /// - Parameter state: Whether the banner shows.
    /// - Returns: The window; the caller closes it.
    private func show(_ state: BannerSwitch) -> NSWindow {
        _ = NSApplication.shared
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BannerList(state: state))
        window.orderFrontRegardless()
        return window
    }

    /// The CPU time used while the main run loop works for two seconds.
    ///
    /// - Returns: Seconds of CPU.
    private func cpuUsedInTwoSeconds() -> TimeInterval {
        let before: TimeInterval = Self.processCPUTime()
        spin(2)
        return Self.processCPUTime() - before
    }

    /// After the indeterminate banner leaves a lazy list, nothing animates.
    func testSlidingBarStopsWhenTheBannerIsRemoved() {
        let state: BannerSwitch = BannerSwitch()
        let window: NSWindow = show(state)
        defer { window.close() }
        // The bar slides for a moment, then the banner goes.
        spin(1.5)
        state.isShown = false
        spin(1)
        XCTAssertLessThan(cpuUsedInTwoSeconds(), Self.idleLimit, "the window still redraws after the banner left")
    }

    /// While the indeterminate banner shows, its bar does move.
    func testSlidingBarMovesWhileTheBannerShows() throws {
        let state: BannerSwitch = BannerSwitch()
        let window: NSWindow = show(state)
        defer { window.close() }
        try XCTSkipIf(NSScreen.screens.isEmpty, "needs a screen: nothing animates without one")
        spin(1)
        XCTAssertGreaterThan(cpuUsedInTwoSeconds(), Self.idleLimit, "the bar does not animate")
    }
}
