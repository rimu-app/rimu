import AppKit
import SwiftUI

/// Replaces one window with another. The app quits when its last window
/// closes, so the old one closes only once the new one is on screen.
@MainActor
enum WindowHandover {
    /// Open a window and close another after it.
    ///
    /// - Parameters:
    ///   - newID: The scene id of the window to open.
    ///   - oldID: The scene id of the window to close.
    ///   - open: Opens windows by scene id.
    ///   - dismiss: Closes windows by scene id.
    static func show(
        _ newID: String, replacing oldID: String, open: OpenWindowAction, dismiss: DismissWindowAction
    ) {
        open(id: newID)
        // Not tied to a view: the one that asked goes away with its window.
        Task { @MainActor in
            for _ in 0..<100 where !isVisible(newID) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            if isVisible(newID) {
                dismiss(id: oldID)
            }
        }
    }

    /// Bring the window of a scene to the front. A closed one shows again:
    /// SwiftUI keeps the window of a `Window` scene. One in the Dock comes out of it.
    ///
    /// - Parameter id: The scene id.
    static func bringForward(_ id: String) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == id }) else {
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    /// Whether the window of a scene is on screen.
    ///
    /// - Parameter id: The scene id, which SwiftUI gives the window as its identifier.
    /// - Returns: `true` while it is visible.
    private static func isVisible(_ id: String) -> Bool {
        NSApp.windows.contains { $0.identifier?.rawValue == id && $0.isVisible }
    }
}
