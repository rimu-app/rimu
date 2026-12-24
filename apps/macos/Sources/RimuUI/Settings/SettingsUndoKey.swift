import AppKit
import SwiftUI

/// Lets `z` undo in the Settings window while its undo toast shows (the
/// toast names the key) and the Gmail keys are in use; with the other
/// presets the toast names `⌘Z`, which is the Edit menu's. Typing in a field is left alone. The main window
/// handles its own keys (`KeyCommandMonitor`).
struct SettingsUndoKey: ViewModifier {
    /// The window model.
    let model: AppModel
    /// The installed monitor, if any.
    @State private var monitor: SettingsUndoKeyMonitor = SettingsUndoKeyMonitor()

    /// Attach the monitor while the content is on screen.
    ///
    /// - Parameter content: The Settings content.
    /// - Returns: The content with the key handled.
    func body(content: Content) -> some View {
        content
            .background(WindowReader { monitor.window = $0 })
            .onAppear {
                monitor.start { [model] in
                    switch model.keymap.preset {
                    case .gmail:
                        break
                    case .appleMail, .outlook:
                        return false
                    }
                    guard let offer = model.undo.offer, UndoToastStyle.showsInSettings(offer) else {
                        return false
                    }
                    Task { await model.undoFromBar() }
                    return true
                }
            }
            .onDisappear { monitor.stop() }
    }
}

/// The key monitor behind `SettingsUndoKey`.
@MainActor
final class SettingsUndoKeyMonitor {
    /// The Settings window.
    weak var window: NSWindow?
    /// The installed monitor.
    private var monitor: Any?

    /// Start listening for a plain `z`.
    ///
    /// - Parameter undo: Undoes when there is something to undo here; returns whether it did.
    func start(undo: @escaping @MainActor () -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window, !(window.firstResponder is NSTextView) else {
                    return false
                }
                let commandLike: Bool = !event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    .isDisjoint(with: [.command, .control, .option])
                guard KeyboardMap.command(characters: event.singleKeyCharacters, hasCommandLikeModifier: commandLike) == .undo else {
                    return false
                }
                // A held key undoes once.
                return event.isARepeat || undo()
            }
            return handled ? nil : event
        }
    }

    /// Stop listening.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
