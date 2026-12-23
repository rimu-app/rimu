import AppKit
import SwiftUI

/// A clear layer over a bar that lies on top of a scroll view: scroll events
/// over the bar scroll the view under it. SwiftUI gives an overlay every
/// event over it, scroll events included, so the bar would stop the wheel.
/// Clicks, hovering and tooltips stay with the bar.
struct ScrollPassThrough: NSViewRepresentable {
    /// Make the layer.
    ///
    /// - Parameter context: Not used.
    /// - Returns: The layer.
    func makeNSView(context: Context) -> Layer { Layer() }

    /// Nothing to update.
    ///
    /// - Parameters:
    ///   - view: The layer.
    ///   - context: Not used.
    func updateNSView(_ view: Layer, context: Context) {}

    /// The view that takes scroll events only.
    final class Layer: NSView {
        /// Be there for scroll events only.
        ///
        /// - Parameter point: The point, in the superview's coordinates.
        /// - Returns: This view for a scroll event over it, else `nil`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
        }

        /// Hand the event to the scroll view under this view.
        ///
        /// - Parameter event: The scroll event.
        override func scrollWheel(with event: NSEvent) {
            var ancestor: NSView? = superview
            while let view = ancestor {
                if let scrollView = scrollView(in: view) {
                    scrollView.scrollWheel(with: event)
                    return
                }
                ancestor = view.superview
            }
            super.scrollWheel(with: event)
        }

        /// The front scroll view in a view that lies under this view's centre.
        ///
        /// - Parameter view: Where to look.
        /// - Returns: The scroll view, or `nil`.
        private func scrollView(in view: NSView) -> NSScrollView? {
            let center: NSPoint = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            for child in view.subviews.reversed() {
                if let found = child as? NSScrollView, found.convert(found.bounds, to: nil).contains(center) {
                    return found
                }
                if let found = scrollView(in: child) {
                    return found
                }
            }
            return nil
        }
    }
}
