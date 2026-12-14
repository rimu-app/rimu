import SwiftUI

/// Shakes the compose window (Zen too) whenever the missing attachment
/// warning holds a Send back with motion allowed (`AttachmentWarning.effects`).
struct AttachmentWarningShake: ViewModifier {
    /// The draft's warning.
    let warning: AttachmentWarning
    /// The compose window.
    let handle: WindowHandle

    /// The content, watching the warning.
    ///
    /// - Parameter content: The window's content.
    /// - Returns: The content.
    func body(content: Content) -> some View {
        content
            .onChange(of: warning.effects) { _, _ in
                if let window = handle.window {
                    WindowShake.shake(window)
                }
            }
    }
}
