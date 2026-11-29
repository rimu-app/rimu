import SwiftUI

/// Gives its content whether the pointer is over it, for button styles that
/// change with hover (a `ButtonStyle` has no hover state of its own).
struct HoverReader<Content: View>: View {
    /// The content for a hover state.
    @ViewBuilder let content: (Bool) -> Content
    /// Whether the pointer is over the content.
    @State private var hovering: Bool = false

    /// The content, tracking the pointer.
    var body: some View {
        content(hovering)
            .onHover { hovering = $0 }
    }
}
