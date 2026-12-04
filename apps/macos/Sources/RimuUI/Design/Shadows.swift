import SwiftUI

extension View {
    /// The Figma "Popover shadow" effect style: black 16 % at y 12 with a 32 pt
    /// blur, and black 8 % at y 0 with a 1 pt blur (SwiftUI radii are half the
    /// Figma blur).
    ///
    /// - Returns: The view with both shadows.
    func popoverShadow() -> some View {
        shadow(color: .black.opacity(0.16), radius: 16, y: 12)
            .shadow(color: .black.opacity(0.08), radius: 0.5, y: 0)
    }
}
