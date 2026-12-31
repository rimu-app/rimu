import SwiftUI

/// Shakes the compose window (Zen too) whenever a Send is held back with
/// motion allowed: by the missing attachment warning, or because the message
/// cannot be encrypted (`ComposeModel.heldSendEffects`).
struct HeldSendShake: ViewModifier {
    /// Counts the Sends held back.
    let effects: Int
    /// The compose window.
    let handle: WindowHandle

    /// The content, watching the count.
    ///
    /// - Parameter content: The window's content.
    /// - Returns: The content.
    func body(content: Content) -> some View {
        content
            .onChange(of: effects) { _, _ in
                if let window = handle.window {
                    WindowShake.shake(window)
                }
            }
    }
}
