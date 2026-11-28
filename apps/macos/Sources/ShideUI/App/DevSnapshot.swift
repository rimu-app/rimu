import AppKit
import WebKit

/// Development aid: lets the app photograph its own window.
///
/// With `SHIDE_SNAPSHOT_DIR` set, the app waits for the window to settle,
/// saves a picture of it, types the keys in `SHIDE_SNAPSHOT_KEYS` (for example
/// `j` to open the first message), saves a second picture and one of the
/// message web view, then quits. The app draws itself, so no screen-recording
/// permission is involved. Used to check layout without a person at the Mac.
/// `SHIDE_SNAPSHOT_APPEARANCE=dark` (or `light`) forces the appearance first,
/// so both modes can be photographed.
@MainActor
public enum DevSnapshot {
    /// Seconds to wait for launch, sync and rendering before each picture.
    private static let settleSeconds: Double = 6

    /// Start the snapshot run if the environment asks for one.
    ///
    /// - Parameter environment: The process environment.
    public static func runIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path: String = environment["SHIDE_SNAPSHOT_DIR"], !path.isEmpty else { return }
        let directory: URL = URL(fileURLWithPath: path, isDirectory: true)
        let keys: String = environment["SHIDE_SNAPSHOT_KEYS"] ?? ""
        NSApp.appearance = appearance(named: environment["SHIDE_SNAPSHOT_APPEARANCE"])
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? await Task.sleep(for: .seconds(settleSeconds))
            saveWindow(to: directory.appendingPathComponent("1-launch.png"))
            for key: Character in keys {
                send(key: key)
                try? await Task.sleep(for: .seconds(0.5))
            }
            try? await Task.sleep(for: .seconds(settleSeconds))
            saveWindow(to: directory.appendingPathComponent("2-after-keys.png"))
            await saveWebView(to: directory.appendingPathComponent("3-message-body.png"))
            saveOtherWindows(to: directory)
            // Quit from the run loop, not from inside this task: the delegate saves
            // drafts asynchronously before quitting, and those main-actor jobs cannot
            // run while a main-actor task is blocked inside `terminate`.
            RunLoop.main.perform {
                // The run loop runs this on the main thread.
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
        }
    }

    /// The forced appearance for a name.
    ///
    /// - Parameter name: "dark", "light", or anything else for the system's.
    /// - Returns: The appearance, or `nil` to follow the system.
    static func appearance(named name: String?) -> NSAppearance? {
        switch name?.lowercased() {
        case "dark":
            return NSAppearance(named: .darkAqua)
        case "light":
            return NSAppearance(named: .aqua)
        default:
            // Deliberate fallback: unset or unknown values follow the system.
            return nil
        }
    }

    /// Save a picture of the main window's content.
    ///
    /// - Parameter url: Where to write the PNG.
    private static func saveWindow(to url: URL) {
        guard let view: NSView = NSApp.windows.first(where: { $0.isVisible })?.contentView?.superview,
            let bitmap: NSBitmapImageRep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Save every other visible window (for example a compose window opened
    /// with `c` in the keys) as `4-window-<n>.png`.
    ///
    /// - Parameter directory: Where to write the PNGs.
    private static func saveOtherWindows(to directory: URL) {
        let windows: [NSWindow] = NSApp.windows.filter(\.isVisible).dropFirst().map { $0 }
        for (index, window) in windows.enumerated() {
            guard let view: NSView = window.contentView?.superview,
                let bitmap: NSBitmapImageRep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(
                to: directory.appendingPathComponent("4-window-\(index + 1).png"))
        }
    }

    /// Save a picture of the message web view, which draws out of process
    /// and so is missing from the window picture.
    ///
    /// - Parameter url: Where to write the PNG.
    private static func saveWebView(to url: URL) async {
        guard let root: NSView = NSApp.windows.first(where: { $0.isVisible })?.contentView,
            let webView: WKWebView = firstWebView(in: root)
        else { return }
        let image: NSImage? = try? await webView.takeSnapshot(configuration: nil)
        guard let tiff: Data = image?.tiffRepresentation, let bitmap: NSBitmapImageRep = NSBitmapImageRep(data: tiff) else {
            return
        }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Find the first web view below a view.
    ///
    /// - Parameter view: The root to search.
    /// - Returns: The web view, or `nil`.
    private static func firstWebView(in view: NSView) -> WKWebView? {
        if let webView: WKWebView = view as? WKWebView { return webView }
        for child: NSView in view.subviews {
            if let found: WKWebView = firstWebView(in: child) { return found }
        }
        return nil
    }

    /// Deliver one key press to the app, as if typed.
    ///
    /// - Parameter key: The character to type.
    private static func send(key: Character) {
        guard let window: NSWindow = NSApp.windows.first(where: { $0.isVisible }) else { return }
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            if let event: NSEvent = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: String(key),
                charactersIgnoringModifiers: String(key), isARepeat: false, keyCode: 0)
            {
                window.makeKeyAndOrderFront(nil)
                NSApp.sendEvent(event)
            }
        }
    }
}
