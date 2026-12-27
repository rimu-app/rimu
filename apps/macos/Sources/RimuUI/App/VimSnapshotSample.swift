import AppKit

/// Development aid for `RIMU_SNAPSHOT_VIM`: Vim mode in the pictures.
extension DevSnapshot {
    /// The keys to type into the open text with Vim mode on.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The keys, none for `on`; `nil` when Vim mode stays as it is.
    static func vimKeys(environment: [String: String]) -> String? {
        environment["RIMU_SNAPSHOT_VIM"].map { $0 == "on" ? "" : $0 }
    }

    /// Whether the block cursor is drawn as in the key window: a snapshot
    /// app is not the active app, so it has none.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: `true` in a snapshot run with `RIMU_SNAPSHOT_VIM`, unless
    ///   `RIMU_SNAPSHOT_VIM_FOCUS=0` asks for the look without the keyboard.
    static func fillsVimCursor(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        SnapshotMode.isOn(environment: environment) && vimKeys(environment: environment) != nil
            && environment["RIMU_SNAPSHOT_VIM_FOCUS"] != "0"
    }

    /// Give the message text of a window the keyboard, a compose window's
    /// before the main window's, and type into it.
    ///
    /// - Parameter keys: The keys.
    static func typeIntoText(_ keys: String) async {
        // The text appears some time after its window or box was opened.
        for _ in 0..<50 {
            try? await Task.sleep(for: .seconds(0.1))
            let windows: [NSWindow] = NSApp.windows.filter(\.isVisible).reversed()
            guard let text = windows.lazy.compactMap({ messageText(in: $0.contentView) }).first, let window = text.window else {
                continue
            }
            // Past the moment the window gives the keyboard to its first field.
            try? await Task.sleep(for: .seconds(1))
            window.makeFirstResponder(text)
            for press: KeyPress in keyPresses(from: keys) {
                send(press, to: window)
            }
            return
        }
    }

    /// The first message text under a view.
    ///
    /// - Parameter view: The view to search.
    /// - Returns: The text view, or `nil` when there is none.
    private static func messageText(in view: NSView?) -> MarkdownEditor.MarkdownTextView? {
        guard let view else {
            return nil
        }
        return view as? MarkdownEditor.MarkdownTextView ?? view.subviews.lazy.compactMap { messageText(in: $0) }.first
    }
}
