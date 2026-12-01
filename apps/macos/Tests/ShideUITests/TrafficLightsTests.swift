import AppKit
import XCTest

@testable import ShideUI

/// The window buttons stay where the design puts them when AppKit lays the
/// title bar out again (as it does on a light/dark change).
@MainActor
final class TrafficLightsTests: XCTestCase {
    /// A titled window with a full-size content view, as the app's windows are.
    private func makeWindow() -> NSWindow {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// Let queued main-thread work run.
    private func settle() async {
        for _ in 0..<3 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    /// After AppKit moves a button back (simulated by moving it), the
    /// placement is re-applied without waiting for a resize or key change.
    func testButtonsReturnAfterTheTitleBarIsLaidOutAgain() async throws {
        let window: NSWindow = makeWindow()
        let lights: TrafficLights = TrafficLights.mainWindow()
        lights.attach(to: window)
        await settle()
        let close: NSButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let zoom: NSButton = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let placedClose: CGPoint = close.frame.origin
        let placedZoom: CGPoint = zoom.frame.origin
        XCTAssertEqual(close.frame.midX, 26, accuracy: 1)
        XCTAssertEqual(zoom.frame.midX - close.frame.midX, 2 * TrafficLights.spacing, accuracy: 1)

        close.setFrameOrigin(CGPoint(x: 7, y: placedClose.y + 9))
        zoom.setFrameOrigin(CGPoint(x: 47, y: placedZoom.y + 9))
        await settle()
        XCTAssertEqual(close.frame.origin, placedClose)
        XCTAssertEqual(zoom.frame.origin, placedZoom)
        lights.detach()
    }

    /// A light/dark change re-applies the placement.
    func testAnAppearanceChangeReappliesThePlacement() async throws {
        let window: NSWindow = makeWindow()
        let lights: TrafficLights = TrafficLights.mainWindow()
        lights.attach(to: window)
        await settle()
        let close: NSButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let placed: CGPoint = close.frame.origin
        lights.detach()
        // Detached: nothing puts a moved button back.
        close.setFrameOrigin(CGPoint(x: 7, y: placed.y + 9))
        await settle()
        XCTAssertNotEqual(close.frame.origin, placed)

        lights.attach(to: nil)
        let again: TrafficLights = TrafficLights.mainWindow()
        again.attach(to: window)
        await settle()
        close.postsFrameChangedNotifications = false
        close.setFrameOrigin(CGPoint(x: 7, y: placed.y + 9))
        close.postsFrameChangedNotifications = true
        window.appearance = NSAppearance(named: window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .aqua : .darkAqua)
        await settle()
        XCTAssertEqual(close.frame.origin, placed)
        again.detach()
    }
}
