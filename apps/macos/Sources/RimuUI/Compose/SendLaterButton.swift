import SwiftUI

/// "Send Later" in the compose window's bottom bar (Figma 496:59825): a
/// 28 pt chevron button right after Send whose menu of times opens above
/// it, its right edge on the button's ("Tomorrow Morning", "Tomorrow
/// Afternoon", "Monday Morning", "Pick Date and Time…" and the note
/// "Sends only while Rimu is open"). A chosen time queues the message for
/// then; nothing is sent before a time is chosen.
struct SendLaterButton: View {
    /// The compose model.
    let model: ComposeModel
    /// The time the menu opened at, while it is open.
    @State private var openedAt: Date?
    /// The button's frame (global), where a click is not "outside" the menu.
    @State private var frame: CGRect = .zero

    /// The button and, while open, its menu.
    var body: some View {
        IconButton(icon: .chevronDown, title: "Send Later", tooltip: "Send Later") {
            openedAt = openedAt == nil ? Date() : nil
        }
        .disabled(model.phase != .editing)
        .menuOpenerAccessibility(isOpen: openedAt != nil)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame = $0 }
        .overlay(alignment: .bottomTrailing) {
            if let openedAt {
                LaterPicker(
                    purpose: .sendLater, anchor: frame, now: openedAt, opensAt: LaterSnapshotSample.composeOpens ?? .menu,
                    onChoose: { date in
                        self.openedAt = nil
                        Task { await model.send(at: date) }
                    },
                    onClose: { self.openedAt = nil }
                )
                .fixedSize()
                // 12 above the button, as drawn (the menu ends 2 above the bar).
                .offset(y: -(frame.height + 12))
            }
        }
        .onAppear {
            // A snapshot run shows the menu or the popover already open.
            if LaterSnapshotSample.composeOpens != nil {
                openedAt = Date()
            }
        }
    }
}
