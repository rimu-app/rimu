import AppKit

/// Makes the app a regular foreground app when started with `swift run`
/// (no bundle) and quits when its window closes.
public final class ShideAppDelegate: NSObject, NSApplicationDelegate {
    /// Become a regular app and come to the front.
    ///
    /// - Parameter notification: Unused.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        Task { @MainActor in DevSnapshot.runIfRequested() }
    }

    /// Quit with the last window, since the app has one window.
    ///
    /// - Parameter sender: The application.
    /// - Returns: `true`.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
