import AppKit
import SwiftUI

/// An invisible 6 pt strip on a column's right edge that resizes it by dragging.
struct ResizeHandle: View {
    /// The column width being resized.
    @Binding var width: CGFloat
    /// The allowed range.
    let range: ClosedRange<CGFloat>
    /// Called when a drag ended.
    var onEnded: @MainActor () -> Void = {}

    /// The width when the drag started.
    @State private var startWidth: CGFloat?

    /// The drag strip with a resize cursor.
    var body: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start: CGFloat = startWidth ?? width
                        startWidth = start
                        width = min(max(start + value.translation.width, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in
                        startWidth = nil
                        onEnded()
                    }
            )
            .accessibilityHidden(true)
    }
}
