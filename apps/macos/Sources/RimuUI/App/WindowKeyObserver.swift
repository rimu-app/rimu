import AppKit

/// Reports when a window gets or loses the keyboard (becomes or resigns key).
@MainActor
final class WindowKeyObserver {
    /// The observed window.
    private weak var window: NSWindow?
    /// Notification observers to remove on detach.
    private var observers: [NSObjectProtocol] = []

    /// Start observing a window (once per window). Reports at once when the
    /// window already has the keyboard.
    ///
    /// - Parameters:
    ///   - window: The window, or `nil` when the view left it (nothing happens).
    ///   - onChange: Called with `true` when the window becomes key, `false` when it resigns.
    func attach(to window: NSWindow?, onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let window, window !== self.window else {
            return
        }
        detach()
        self.window = window
        let changes: [(Notification.Name, Bool)] = [
            (NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false),
        ]
        for (name, isKey) in changes {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { onChange(isKey) }
                }
            )
        }
        if window.isKeyWindow {
            onChange(true)
        }
    }

    /// Stop observing.
    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        window = nil
    }
}
