import SwiftUI

/// The lock of an encrypted message that Rimu opened (Figma "46 ·
/// Encrypted mail"): `icon/lock` in status/success, 16 pt, 6 after the
/// sender's address in the expanded message's From row and before the
/// signature mark. A click opens the popover under it. The lock sits 1
/// below the top of the row's 18 pt line and does not make the row taller.
struct EncryptionMark: View {
    /// What the popover says.
    let details: EncryptionNote.Details
    /// Whether the popover is open.
    let isOpen: Bool
    /// Opens or closes the popover (a click on the lock).
    let onToggle: @MainActor () -> Void
    /// Closes the popover (Esc, a click away).
    let onClose: @MainActor () -> Void

    /// The lock's frame (global), where a click is not "outside" the popover.
    @State private var markFrame: CGRect = .zero

    /// The icon's edge.
    private static var edge: CGFloat { Metrics.scaled(16) }
    /// How far above the sender's text baseline the icon's top sits: the
    /// baseline of the 13/18 Headline is 13.5 down its line and the icon
    /// starts 1 down.
    private nonisolated static var rise: CGFloat { Metrics.scaled(12.5) }

    /// The lock and, while open, its popover.
    var body: some View {
        Button(action: onToggle) {
            IconView(.lock, size: Self.edge, color: Palette.success)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(details.title)
        .menuOpenerAccessibility(isOpen: isOpen)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { markFrame = $0 }
        // Drawn by the card, above its border and the reply bar under it.
        .cardPopover(isOpen: isOpen, offset: CGSize(width: -Metrics.scaled(16), height: Self.edge + Metrics.scaled(6))) {
            EncryptionPopover(details: details, anchor: markFrame, onClose: onClose)
        }
        // Shorter than the icon for layout, so the row keeps its height;
        // the icon hangs below this frame.
        .frame(width: Self.edge, height: Metrics.scaled(10), alignment: .top)
        .alignmentGuide(.firstTextBaseline) { dimensions in dimensions[.top] + Self.rise }
    }
}

/// The encryption popover (Figma "Reading view, encryption details"): the
/// note popover card with the heading "ENCRYPTED" (padding 6/0/4/10) over
/// one text (Body, text/primary, 13/18; padding 2/10/8/10) and one row as
/// the trackers popover has them (padding 6/10, 8 apart): the label (Body,
/// text/primary, filling) and its value (Caption, text/tertiary). Esc or a
/// click outside it (and outside the lock) closes it.
struct EncryptionPopover: View {
    /// What the popover says.
    let details: EncryptionNote.Details
    /// The lock's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the popover.
    let onClose: @MainActor () -> Void

    /// The popover card.
    var body: some View {
        NotePopoverCard(anchor: anchor, label: details.title, onClose: onClose) {
            NotePopoverHeading(title: details.heading)
            // Body is 13/18 in the design: 1 above and below the 16 pt line.
            Text(details.text)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
                .padding(.trailing, 10)
                .padding(.bottom, 8)
                .padding(.leading, 10)
            TrackersPopoverRow(row: TrackerRow(id: 0, title: details.label, host: details.value))
        }
    }
}
