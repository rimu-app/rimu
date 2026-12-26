import SwiftUI

/// The "Remote content" button of a message's sender row (Figma "42 ·
/// Quieter remote content note", "Option A · Shield button in the header"):
/// what a message from an always-loaded sender has in the place of the
/// remote content note's line. An icon button like its neighbours
/// (`icon/shield`, text/secondary, bg/hover under the pointer), in its
/// Active state while its popover is open; the popover hangs 4 below it,
/// right-aligned with it so it stays inside the pane.
struct RemoteContentButton: View {
    /// What the popover says and lists.
    let note: RemoteContentNote
    /// Whether the popover is open.
    let isOpen: Bool
    /// Opens or closes the popover (a click on the button).
    let onToggle: @MainActor () -> Void
    /// Closes the popover (Esc, a click away).
    let onClose: @MainActor () -> Void
    /// The popover's "Stop" was pressed.
    let onStop: @MainActor () -> Void

    /// The button's frame (global), where a click is not "outside" the popover.
    @State private var buttonFrame: CGRect = .zero

    /// The button and, while open, its popover.
    var body: some View {
        IconButton(
            icon: note.icon, title: RemoteContentNote.buttonTitle, caption: "Remote", isActive: isOpen, action: onToggle)
            .menuOpenerAccessibility(isOpen: isOpen)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { buttonFrame = $0 }
            .overlay(alignment: .topTrailing) {
                if isOpen {
                    RemoteContentPopover(note: note, anchor: buttonFrame, onClose: onClose, onStop: onStop)
                        .fixedSize()
                        .offset(y: buttonFrame.height + 4)
                }
            }
    }
}

/// The remote content popover (Figma "Option A · Shield button clicked"):
/// the note popover card with the heading "REMOTE CONTENT", then one row
/// (padding 2/10/8/10, 12 apart, centred): the sentence "Always loaded for
/// <sender>." (Body, text/primary, 13/18, wrapping, filling) and the
/// "Stop" button beside it. Under it the trackers blocked, as the trackers
/// popover lists them; where trackers were blocked and none can be listed,
/// one row with their count. Esc or a click outside it (and outside the
/// button) closes it.
struct RemoteContentPopover: View {
    /// What the popover says and lists.
    let note: RemoteContentNote
    /// The button's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the popover.
    let onClose: @MainActor () -> Void
    /// "Stop" was pressed.
    let onStop: @MainActor () -> Void

    /// The popover card.
    var body: some View {
        let rows: [TrackerRow] = TrackerRow.rows(of: note.blockedTrackers)
        NotePopoverCard(anchor: anchor, label: RemoteContentNote.buttonTitle, onClose: onClose) {
            NotePopoverHeading(title: RemoteContentNote.popoverHeading)
            HStack(alignment: .center, spacing: 12) {
                // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
                Text(note.summary)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineSpacing(2)
                    // The sender row it hangs from is one line; the sentence wraps.
                    .lineLimit(nil)
                    .padding(.vertical, 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PopoverButton(title: RemoteContentAction.stop.title, action: onStop)
            }
            .padding(.top, 2)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
            .padding(.leading, 10)
            if !rows.isEmpty {
                TrackersPopoverList(rows: rows)
            } else if let count = note.trackersBlockedCount {
                TrackersPopoverRow(row: TrackerRow(id: 0, title: count, host: nil))
            }
        }
    }
}
