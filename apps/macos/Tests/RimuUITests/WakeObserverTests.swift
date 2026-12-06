import AppKit
import XCTest

@testable import RimuUI

/// The observer that reports the Mac waking from sleep.
@MainActor
final class WakeObserverTests: XCTestCase {
    /// Every wake is reported, other notifications are not, and nothing is
    /// reported after stopping.
    func testReportsEachWakeUntilStopped() {
        let center: NotificationCenter = NotificationCenter()
        var wakes: Int = 0
        let observer: WakeObserver = WakeObserver(center: center) { wakes += 1 }

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(wakes, 2)

        observer.stop()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(wakes, 2)
    }
}
