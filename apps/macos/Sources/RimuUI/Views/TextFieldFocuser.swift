import AppKit
import SwiftUI

/// Gives keyboard focus to the text field it is attached to, through AppKit.
///
/// SwiftUI's `@FocusState` cannot take the keyboard away from an AppKit view
/// that holds it, such as the message web view after a message was opened,
/// so `/` did nothing once a message was on screen. This asks the window
/// directly: put it in the `.background` of a `TextField` and bump `token`.
struct TextFieldFocuser: NSViewRepresentable {
    /// Focus the field each time this value changes.
    let token: Int

    /// Create the invisible probe.
    ///
    /// - Parameter context: Holds the last seen token.
    /// - Returns: An empty view placed next to the text field.
    func makeNSView(context: Context) -> ProbeView {
        context.coordinator.token = token
        return ProbeView()
    }

    /// Focus the neighbouring text field when the token changed.
    ///
    /// - Parameters:
    ///   - view: The probe.
    ///   - context: Holds the last seen token.
    func updateNSView(_ view: ProbeView, context: Context) {
        guard context.coordinator.token != token else {
            return
        }
        context.coordinator.token = token
        view.focusField()
    }

    /// The probe: focuses the field next to it, at once or, when it is not
    /// in a window yet (a field that has just appeared), as soon as it is.
    final class ProbeView: NSView {
        /// Whether the field is to be focused once there is a window.
        private var isWaiting: Bool = false

        /// Focus the field after the current update, when the view tree is settled.
        func focusField() {
            isWaiting = true
            DispatchQueue.main.async { [weak self] in
                self?.focusWaitingField()
            }
        }

        /// Focus the field if that was asked for before there was a window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if isWaiting, window != nil {
                focusField()
            }
        }

        /// Focus the field that was asked for, if it is on screen.
        private func focusWaitingField() {
            guard isWaiting, let window, let field: NSTextField = TextFieldFocuser.nearestTextField(to: self) else {
                return
            }
            isWaiting = false
            window.makeFirstResponder(field)
        }
    }

    /// Remembers the token already acted on.
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// The last token seen.
    final class Coordinator {
        /// The token already acted on.
        var token: Int = 0
    }

    /// The text field a probe view stands for: among the editable text
    /// fields of the smallest enclosing ancestor that has any, the one whose
    /// frame contains the probe's centre, else the one nearest to it.
    ///
    /// SwiftUI often hosts every text field of a window as siblings under one
    /// view, so the first field found in the tree is not necessarily the
    /// probe's own (the search field would answer for the quick reply's
    /// address input); geometry decides.
    ///
    /// - Parameter view: The probe, placed over (or behind) its field.
    /// - Returns: The field, or `nil` when there is none.
    static func nearestTextField(to view: NSView) -> NSTextField? {
        let centre: CGPoint = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        var ancestor: NSView? = view.superview
        while let current = ancestor {
            let fields: [NSTextField] = textFields(in: current)
            if !fields.isEmpty {
                let frames: [CGRect] = fields.map { $0.convert($0.bounds, to: nil) }
                return closest(to: centre, among: frames).map { fields[$0] }
            }
            ancestor = current.superview
        }
        return nil
    }

    /// The frame for a point: the first that contains it, else the one whose
    /// nearest edge is closest.
    ///
    /// - Parameters:
    ///   - point: The point.
    ///   - frames: The candidates.
    /// - Returns: The chosen index, or `nil` when there are no frames.
    static func closest(to point: CGPoint, among frames: [CGRect]) -> Int? {
        if let inside = frames.firstIndex(where: { $0.contains(point) }) {
            return inside
        }
        let distance: (CGRect) -> CGFloat = { frame in
            let dx: CGFloat = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy: CGFloat = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }

    /// Every editable text field below a view, depth first.
    ///
    /// - Parameter view: The root to search.
    /// - Returns: The fields in tree order.
    private static func textFields(in view: NSView) -> [NSTextField] {
        if let field: NSTextField = view as? NSTextField, field.isEditable {
            return [field]
        }
        return view.subviews.flatMap { textFields(in: $0) }
    }
}
