import SwiftUI

/// The Figma "Icon button": a 16 pt icon (growing with the text size) in a
/// 28x28 hit area, radius 6, with
/// bg/hover under the pointer. Its Active state (`isActive`, a toggle that is
/// on) has a bg/selected fill. A button with a `caption` shows it under the
/// icon where the window has titles on (`showsIconTitles`; Figma "62 · Titles
/// under icons"): the icon and the title 1 apart, 3 above and below and 4 at
/// the sides.
struct IconButton: View {
    /// The icon.
    let icon: Icon
    /// The accessible title (also the default tooltip).
    let title: String
    /// The tooltip; defaults to the title.
    var tooltip: String?
    /// The short title under the icon where titles show; `nil` for a button
    /// that is always only an icon.
    var caption: String?
    /// The button's narrowest width while it shows its caption.
    var captionedMinWidth: CGFloat = IconTitles.minWidth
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
    /// Whether the window shows titles under icons.
    @Environment(\.showsIconTitles) private var showsIconTitles: Bool

    /// The fill under the icon: bg/selected when active, bg/hover under the pointer, else none.
    private var fill: Color {
        if isActive {
            return Palette.selected
        }
        return hovering && isEnabled ? Palette.hover : Color.clear
    }

    /// The caption while it shows.
    private var shownCaption: String? {
        showsIconTitles ? caption : nil
    }

    /// The icon, with the caption while it shows, on its fill.
    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                IconView(icon, size: Metrics.scaled(16), color: color, facetColor: facetColor)
                    .rotationEffect(iconRotation)
                if let shownCaption {
                    Text(shownCaption)
                        .font(Typography.iconTitle)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(height: Metrics.scaled(12))
                }
            }
                .padding(.vertical, shownCaption == nil ? 6 : 3)
                .padding(.horizontal, shownCaption == nil ? 6 : 4)
                .frame(minWidth: shownCaption == nil ? nil : Metrics.scaled(captionedMinWidth))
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
