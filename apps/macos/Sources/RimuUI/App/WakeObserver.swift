import AppKit

/// Reports when the Mac wakes from sleep.
///
/// Connections that were open when the Mac went to sleep are usually dead
/// when it wakes, and the time limits that would notice do not count time
/// asleep, so the app checks its connections on every wake.
@MainActor
final class WakeObserver {
    /// Where the wake notification is observed.
    private let center: NotificationCenter
    /// The registered observer, until stopped.
    private var observer: NSObjectProtocol?

    /// Start reporting wakes.
    ///
    /// - Parameters:
    ///   - center: Where the wake notification is posted (the workspace's center in the app).
    ///   - onWake: Called on the main actor after every wake.
    init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        onWake: @escaping @MainActor @Sendable () -> Void
    ) {
        self.center = center
        observer = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onWake() }
        }
    }

    /// Stop reporting wakes.
    func stop() {
        if let observer {
            center.removeObserver(observer)
        }
        observer = nil
    }
}
