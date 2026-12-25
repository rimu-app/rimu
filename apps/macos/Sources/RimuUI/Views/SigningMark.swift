import SwiftUI

/// The mark of a signed message (Figma "45 · Signed mail"): a 16 pt icon
/// 6 after the sender's address in the expanded message's From row.
/// `icon/seal-check` in status/success when the sender's signature holds,
/// `icon/seal` in text/tertiary when there is no key to check it with,
/// `icon/alert` in status/danger when something is wrong. A click opens the
/// popover under it. The mark sits 1 below the top of the row's 18 pt line
/// and does not make the row taller.
struct SigningMark: View {
    /// What the mark and its popover say.
    let note: SigningNote
    /// Whether the popover is open.
    let isOpen: Bool
    /// Opens or closes the popover (a click on the mark).
    let onToggle: @MainActor () -> Void
    /// Closes the popover (Esc, a click away).
    let onClose: @MainActor () -> Void
    /// Adds a key for the sender ("Add Key…", with the sender's address).
    let onAddKey: @MainActor (String) -> Void

    /// The mark's frame (global), where a click is not "outside" the popover.
    @State private var markFrame: CGRect = .zero

    /// The icon's edge.
    private static var edge: CGFloat { Metrics.scaled(16) }
    /// How far above the sender's text baseline the icon's top sits: the
    /// baseline of the 13/18 Headline is 13.5 down its line and the icon
    /// starts 1 down.
    private nonisolated static var rise: CGFloat { Metrics.scaled(12.5) }

    /// The mark and, while open, its popover.
    var body: some View {
        Button(action: onToggle) {
            IconView(icon, size: Self.edge, color: color)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note.title)
        .menuOpenerAccessibility(isOpen: isOpen)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { markFrame = $0 }
        // Drawn by the card, above its border and the reply bar under it.
        .cardPopover(isOpen: isOpen, offset: CGSize(width: -Metrics.scaled(16), height: Self.edge + Metrics.scaled(6))) {
            SigningPopover(note: note, anchor: markFrame, onClose: onClose, onAddKey: onAddKey)
        }
        // Shorter than the icon for layout, so the row keeps its height;
        // the icon hangs below this frame.
        .frame(width: Self.edge, height: Metrics.scaled(10), alignment: .top)
        .alignmentGuide(.firstTextBaseline) { dimensions in dimensions[.top] + Self.rise }
    }

    /// The icon for the note's mark.
    private var icon: Icon {
        switch note.mark {
        case .signed, .signedUnverified: return .sealCheck
        case .unchecked: return .seal
        case .problem: return .alert
        }
    }

    /// The icon's line colour for the note's mark.
    private var color: Color {
        switch note.mark {
        case .signed: return Palette.success
        case .signedUnverified: return Palette.textSecondary
        case .unchecked: return Palette.textTertiary
        case .problem: return Palette.danger
        }
    }
}

/// The signature popover (Figma "Reading view, signature details"): the note
/// popover card with the heading ("SIGNED", "SIGNATURE NOT VALID"; padding
/// 6/0/4/10) over one wrapping text (Body, text/primary, 13/18; padding
/// 2/10/8/10): the signer's address, or what is wrong. A good signature
/// adds rows as the trackers popover has them (padding 6/10, 8 apart): the
/// label (Body, text/primary, filling) and its value (Caption,
/// text/tertiary). When there is no key for the sender, "Add Key…" follows
/// the text (Figma "Missing key"): a ghost button with a text/accent label
/// in line with the text, 2 above and below. Esc or a click outside it (and outside the mark) closes it.
struct SigningPopover: View {
    /// What the popover says.
    let note: SigningNote
    /// The mark's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the popover.
    let onClose: @MainActor () -> Void
    /// Adds a key for the sender ("Add Key…", with the sender's address).
    let onAddKey: @MainActor (String) -> Void

    /// The popover card.
    var body: some View {
        NotePopoverCard(anchor: anchor, label: note.title, onClose: onClose) {
            NotePopoverHeading(title: note.heading)
            // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
            Text(note.text)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineSpacing(2)
                // The sender row it hangs from is one line; the text wraps.
                .lineLimit(nil)
                .padding(.vertical, 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
                .padding(.trailing, 10)
                .padding(.bottom, 8)
                .padding(.leading, 10)
            if let address = note.addKeyAddress {
                RemoteContentLink(title: SigningNote.addKey, leading: 10, trailing: 12) { onAddKey(address) }
                    .padding(.vertical, 2)
            }
            ForEach(note.rows) { row in
                TrackersPopoverRow(row: TrackerRow(id: row.id, title: row.label, host: row.value))
            }
        }
    }
}
