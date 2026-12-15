import SwiftUI

/// The trackers popover (Figma 201:24144), opened by the remote content
/// note's trackers link: 300 wide, radius 10, bg/elevated, a 1 pt
/// border/subtle, the Popover shadow, padding 6. "TRACKERS BLOCKED"
/// (Section, text/tertiary, padding 6/0/4/10), then one row per tracker
/// (padding 6/10, 8 apart): the vendor (Body, text/primary, filling) and its
/// host (Caption, text/tertiary); a tracker that is not on the list shows its
/// host alone. Esc or a click outside it (and outside the link) closes it.
struct TrackersPopover: View {
    /// The rows, in the rendering's order.
    let rows: [TrackerRow]
    /// The link's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the popover.
    let onClose: @MainActor () -> Void

    /// The popover's width.
    static let width: CGFloat = NotePopoverCard<EmptyView>.width

    /// The popover card.
    var body: some View {
        NotePopoverCard(anchor: anchor, label: "Trackers blocked", onClose: onClose) {
            TrackersPopoverList(rows: rows)
        }
    }
}

/// The trackers of a note popover: "TRACKERS BLOCKED" over one row per
/// tracker. The trackers popover is this alone; the remote content popover
/// of an always-loaded sender ends with it.
struct TrackersPopoverList: View {
    /// The rows, in the rendering's order.
    let rows: [TrackerRow]

    /// The heading and the rows.
    var body: some View {
        NotePopoverHeading(title: "TRACKERS BLOCKED")
        ForEach(rows) { row in
            TrackersPopoverRow(row: row)
        }
    }
}

/// The card of the remote content note's popovers (the trackers popover,
/// Figma 201:24144, the (i) popover and an always-loaded sender's popover): 300 wide, radius 10, bg/elevated,
/// a 1 pt border/subtle, the Popover shadow, padding 6, its rows stacked.
/// Esc or a click outside it (and outside its anchor) closes it.
struct NotePopoverCard<Content: View>: View {
    /// The anchor's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// The card's accessibility label.
    let label: String
    /// Closes the popover.
    let onClose: @MainActor () -> Void
    /// The rows.
    @ViewBuilder let content: () -> Content
    /// Esc while the popover is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the popover on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The card's width.
    static var width: CGFloat { Metrics.scaled(300) }

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(6)
        .frame(width: Self.width, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        // A click on the card is not a click on the row it hangs from.
        .swallowsRowTap()
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            clicks.insideFrames = [frame, anchor]
        }
        .background(WindowReader { window in
            keys.window = window
            clicks.window = window
        })
        .onAppear {
            keys.start { key in handle(key) }
            clicks.start { onClose() }
        }
        .onDisappear {
            keys.stop()
            clicks.stop()
        }
        .menuAccessibility(label: label, focusesCard: true)
    }

    /// Close on Esc; every other key goes on to the window.
    ///
    /// - Parameter key: The key pressed.
    /// - Returns: Whether the popover used it.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .close:
            onClose()
            return true
        case .up, .down, .run:
            return false
        }
    }
}

/// The heading row of a note popover ("TRACKERS BLOCKED"): Section,
/// text/tertiary, 14 high, padding 6/0/4/10.
struct NotePopoverHeading: View {
    /// The heading, in capitals as designed.
    let title: String

    /// The heading.
    var body: some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
            .padding(.top, 6)
            .padding(.bottom, 4)
            .padding(.leading, 10)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row of the trackers popover: padding 6/10, 8 apart; the vendor (Body,
/// text/primary, filling, shortening first) and the host (Caption,
/// text/tertiary, whole), or the host alone in the vendor's place for a tracker that is not on the list.
struct TrackersPopoverRow: View {
    /// The row.
    let row: TrackerRow

    /// The row.
    var body: some View {
        HStack(spacing: 8) {
            Text(row.title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            if let host = row.host {
                Text(host)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: Metrics.scaled(14))
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
    }
}
