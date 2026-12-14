import SwiftUI

/// The note's (i) button (Figma "Remote content note", States "Blocked
/// unverified" and "Loaded once unverified"): a 28 × 28 hit area, radius 6,
/// no fill at rest and bg/hover under the pointer like the note's ghost
/// links, holding `icon/info` at 14 pt in text/secondary. No tooltip.
struct RemoteContentWhyButton: View {
    /// Opens or closes the popover.
    let action: () -> Void

    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false

    /// The button.
    var body: some View {
        Button(action: action) {
            IconView(.info, size: Metrics.scaled(14), color: Palette.textSecondary)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                .frame(width: Metrics.scaled(28), height: Metrics.scaled(28))
                .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(RemoteContentItem.why.accessibilityLabel)
    }
}

/// The (i) popover: the note popover card with the heading ("SENDER NOT
/// VERIFIED", "IN JUNK"; padding 6/0/4/10, as "TRACKERS BLOCKED") over one
/// wrapping text (Body, text/primary, 13/18; padding 2/10/8/10). Esc or a
/// click outside it (and outside the button) closes it.
struct RemoteContentWhyPopover: View {
    /// What the popover says.
    let why: RemoteContentWhy
    /// The button's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the popover.
    let onClose: @MainActor () -> Void

    /// The popover card.
    var body: some View {
        NotePopoverCard(anchor: anchor, label: why.heading, onClose: onClose) {
            NotePopoverHeading(title: why.heading)
            // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
            Text(why.text)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineSpacing(2)
                .padding(.vertical, 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
                .padding(.trailing, 10)
                .padding(.bottom, 8)
                .padding(.leading, 10)
        }
    }
}
