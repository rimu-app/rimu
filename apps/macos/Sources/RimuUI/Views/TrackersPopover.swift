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
    /// Esc while the popover is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the popover on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The popover's width.
    static let width: CGFloat = 300

    /// The popover card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("TRACKERS BLOCKED")
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: 14)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .padding(.leading, 10)
            ForEach(rows) { row in
                TrackersPopoverRow(row: row)
            }
        }
        .padding(6)
        .frame(width: Self.width, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trackers blocked")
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
                .frame(height: 18)
            if let host = row.host {
                Text(host)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: 14)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
    }
}
