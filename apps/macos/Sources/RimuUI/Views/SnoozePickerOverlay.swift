import SwiftUI

/// The Snooze menu over the main window (Figma "Snooze menu" 496:59217):
/// under the reading pane's Snooze button, its right edge on the button's
/// and 6 below it; at the point of the right-click menu it was chosen
/// from; or, opened by its key with no button on screen, at the top of the
/// window, centred. It is kept inside the window.
struct SnoozePickerOverlay: View {
    /// The main window model.
    let model: AppModel
    /// The open menu.
    let picker: SnoozePickerState

    /// The menu at its place.
    var body: some View {
        GeometryReader { proxy in
            let frame: CGRect = proxy.frame(in: .global)
            let stage: LaterPicker.Stage = picker.opensAtPick ? .pick : .menu
            let origin: CGPoint = Self.origin(
                place: picker.place, button: model.snoozeButtonFrame,
                size: LaterPicker.size(of: stage, purpose: .snooze, now: picker.now, scale: Metrics.factor), in: frame)
            LaterPicker(
                purpose: .snooze, anchor: anchor, now: picker.now, opensAt: stage,
                onChoose: { date in Task { await model.chooseSnooze(until: date) } },
                onClose: { model.closeSnoozePicker() }
            )
            .fixedSize()
            .offset(x: origin.x, y: origin.y)
        }
    }

    /// The button's frame when the menu hangs from it: a click on the button is not "outside".
    private var anchor: CGRect {
        switch picker.place {
        case .toolbar:
            return model.snoozeButtonFrame ?? .zero
        case .point, .window:
            return .zero
        }
    }

    /// Where the card's top-left corner goes, in the overlay's coordinates.
    ///
    /// - Parameters:
    ///   - place: Where the menu was asked for.
    ///   - button: The Snooze button's frame (global), if on screen.
    ///   - size: The card's size.
    ///   - frame: The overlay's frame (global).
    /// - Returns: The origin, kept 8 from the overlay's edges.
    static func origin(place: SnoozePickerState.Place, button: CGRect?, size: CGSize, in frame: CGRect) -> CGPoint {
        let wanted: CGPoint
        switch place {
        case .toolbar:
            if let button {
                wanted = CGPoint(x: button.maxX - frame.minX - size.width, y: button.maxY - frame.minY + 6)
            } else {
                wanted = CGPoint(x: (frame.width - size.width) / 2, y: 120)
            }
        case .point(let point):
            wanted = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        case .window:
            wanted = CGPoint(x: (frame.width - size.width) / 2, y: 120)
        }
        return CGPoint(
            x: min(max(RowMenu.margin, wanted.x), max(RowMenu.margin, frame.width - size.width - RowMenu.margin)),
            y: min(max(RowMenu.margin, wanted.y), max(RowMenu.margin, frame.height - size.height - RowMenu.margin)))
    }
}
