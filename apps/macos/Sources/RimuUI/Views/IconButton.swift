import SwiftUI

/// The Figma "Icon button": a 16 pt icon (growing with the text size) in a
/// 28x28 hit area, radius 6, with
/// bg/hover under the pointer. Its Active state (`isActive`, a toggle that is
/// on) has a bg/selected fill.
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
    /// Whether the button shows its Active state (bg/selected).
    var isActive: Bool = false
    /// How far the icon is turned (a chevron that points up).
    var iconRotation: Angle = .zero
    /// What the button does.
    let action: () -> Void

    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false
    /// Whether the button is enabled (dims the icon when not).
    @Environment(\.isEnabled) private var isEnabled: Bool

    /// The fill under the icon: bg/selected when active, bg/hover under the pointer, else none.
    private var fill: Color {
        if isActive {
            return Palette.selected
        }
        return hovering && isEnabled ? Palette.hover : Color.clear
    }

    /// The icon with its fill.
    var body: some View {
        Button(action: action) {
            IconView(icon, size: Metrics.scaled(16), color: color, facetColor: facetColor)
                .rotationEffect(iconRotation)
                .padding(6)
                .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tooltip ?? title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}
