import AppKit

/// Tells whether the main window's keys reach the message list, as AppKit
/// sees it: the window is key and no text field is being edited.
///
/// The list's single keys (`j`, `k`, the arrows, `e` …) are read from the
/// application's event stream (`KeyCommandMonitor`), wherever SwiftUI's own
/// focus is, so `@FocusState` says nothing about them: after launch, after a
/// click on the reading pane, or once an opened message's web view has taken
/// the first responder, the list still gets the keys while `@FocusState` is
/// somewhere else. The current row's focus ring follows this observer instead
/// (`RowLook.listTakesKeys`, `RowLook.outline`).
@MainActor
final class ListKeyboardObserver {
    /// Whether a window is the key window; replaced in tests, where no window is.
    var isKeyWindow: @MainActor (NSWindow) -> Bool = { $0.isKeyWindow }
    /// The window being watched.
    private weak var window: NSWindow?
    /// The first-responder observation of the window.
    private var observation: NSKeyValueObservation?
    /// The key-window notification observers of the window.
    private var tokens: [NSObjectProtocol] = []
    /// Called with the new state when it changes.
    private var onChange: (@MainActor (Bool) -> Void)?
    /// The last state reported, so an unchanged state is not reported again.
    private var lastReported: Bool?

    /// Whether a text field is being edited: a text view is the first
    /// responder (a field's editor is one), which is also when
    /// `KeyCommandMonitor` leaves single keys to the field.
    ///
    /// - Parameter firstResponder: The window's first responder.
    /// - Returns: `true` while typing goes into text.
    static func isTyping(_ firstResponder: NSResponder?) -> Bool {
        firstResponder is NSTextView
    }

    /// Watch a window (or stop, with `nil`) and report whether its keys reach
    /// the list: once at the start, then on every change of the first
    /// responder and of the key window.
    ///
    /// - Parameters:
    ///   - window: The main window, or `nil` when it is gone.
    ///   - onChange: Called on the main thread with the new state, on a later
    ///     run loop turn so SwiftUI state is never changed during a view update.
    func attach(to window: NSWindow?, onChange: @escaping @MainActor (Bool) -> Void) {
        observation = nil
        for token: NSObjectProtocol in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        tokens = []
        lastReported = nil
        self.window = window
        self.onChange = window == nil ? nil : onChange
        guard let window else {
            return
        }
        for name: Notification.Name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            tokens.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
        }
        observation = window.observe(\.firstResponder, options: [.initial, .new]) { [weak self] _, _ in
            // Key-value notifications for the first responder arrive on the main thread.
            MainActor.assumeIsolated { self?.report() }
        }
    }

    /// Report the state if it changed.
    private func report() {
        guard let window else {
            return
        }
        let takesKeys: Bool = RowLook.listTakesKeys(
            isKeyWindow: isKeyWindow(window), isTyping: Self.isTyping(window.firstResponder))
        guard takesKeys != lastReported else {
            return
        }
        lastReported = takesKeys
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(takesKeys)
        }
    }
}
