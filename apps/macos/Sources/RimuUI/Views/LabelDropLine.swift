import SwiftUI

/// The line that shows between which rows a dragged label lands (Figma
/// "Folder levels"): 2 pt in the accent colour, with a hollow 6 pt circle at
/// its left end, from the arrow's place at its level to the right edge.
struct LabelDropLine: View {
    /// The circle's size, which is the height of the whole.
    static let height: CGFloat = 6

    /// The circle and the line.
    var body: some View {
        HStack(spacing: 0) {
            Circle().strokeBorder(Palette.accent, lineWidth: 2).frame(width: Self.height, height: Self.height)
            Rectangle().fill(Palette.accent).frame(height: 2)
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Draw the drop line of a dragged label at this row's edge, in the middle of the 1 pt between two rows.
    ///
    /// - Parameters:
    ///   - drop: Where the label lands now.
    ///   - row: This row.
    /// - Returns: The row, with the line when the place is at one of its edges.
    @ViewBuilder
    func labelDropLine(_ drop: LabelDrop?, on row: LabelRow) -> some View {
        if case .between(let gap) = drop, gap.row == row.path {
            let isTop: Bool = gap.edge == .top
            let past: CGFloat = LabelDropLine.height / 2 + 0.5
            overlay(alignment: isTop ? .top : .bottom) {
                LabelDropLine()
                    .padding(.leading, LabelDropPlanner.leading + CGFloat(gap.depth - row.depth) * LabelDropPlanner.indent)
                    .offset(y: isTop ? -past : past)
            }
        } else {
            self
        }
    }
}
