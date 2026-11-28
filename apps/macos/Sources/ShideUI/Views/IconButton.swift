import SwiftUI

/// The Figma "Icon button": a 16 pt icon in a 28x28 hit area, radius 6, with
/// bg/hover under the pointer.
struct IconButton: View {
    /// The icon.
    let icon: Icon
    /// The accessible title (also the default tooltip).
    let title: String
    /// The tooltip; defaults to the title.
    var tooltip: String?
    /// The line colour of the icon.
    var color: Color = Palette.textSecondary
    /// The facet colour of the icon.
    var facetColor: Color = Palette.iconFacet
    /// What the button does.
    let action: () -> Void

    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false
    /// Whether the button is enabled (dims the icon when not).
    @Environment(\.isEnabled) private var isEnabled: Bool

    /// The icon with its hover fill.
    var body: some View {
        Button(action: action) {
            IconView(icon, color: color, facetColor: facetColor)
                .padding(6)
                .background(
                    hovering && isEnabled ? Palette.hover : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tooltip ?? title)
        .accessibilityLabel(title)
    }
}
