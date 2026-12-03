import CoreGraphics
import Foundation

/// Where the quick reply's recipients row puts its items (Figma "Cc link,
/// and chips wrapping to a second line"): left to right, 8 apart, wrapping
/// onto further lines 6 apart, each line's items centred on it; the trailing
/// item (the From control) sits at the right end of the first line, which
/// is shorter by its width and a gap. Nothing is truncated unless a single
/// item is wider than a whole line.
public enum RecipientsFlow {
    /// The arranged row.
    public struct Arrangement: Equatable, Sendable {
        /// Each item's frame, in order.
        public let frames: [CGRect]
        /// The trailing item's frame.
        public let trailing: CGRect
        /// The size the row takes.
        public let size: CGSize
    }

    /// Arrange items and a trailing item in a width.
    ///
    /// - Parameters:
    ///   - sizes: The items' natural sizes, in order.
    ///   - trailing: The trailing item's natural size; `nil` when there is
    ///     none (the first line then has the whole width).
    ///   - width: The available width.
    ///   - spacing: The gap between items on a line.
    ///   - lineSpacing: The gap between lines.
    /// - Returns: The frames and the total size.
    public static func arrange(
        sizes: [CGSize], trailing: CGSize?, width: CGFloat, spacing: CGFloat = 8, lineSpacing: CGFloat = 6
    ) -> Arrangement {
        let reserve: CGFloat = trailing.map { $0.width + spacing } ?? 0
        let trailing: CGSize = trailing ?? .zero
        var lines: [[Int]] = [[]]
        var x: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            let available: CGFloat = lines.count == 1 ? max(0, width - reserve) : width
            if x > 0, x + size.width > available {
                lines.append([])
                x = 0
            }
            lines[lines.count - 1].append(index)
            x += min(size.width, width) + spacing
        }
        var frames: [CGRect] = Array(repeating: .zero, count: sizes.count)
        var trailingFrame: CGRect = .zero
        var y: CGFloat = 0
        for (number, line) in lines.enumerated() {
            let itemsHeight: CGFloat = line.map { sizes[$0].height }.max() ?? 0
            let height: CGFloat = number == 0 ? max(itemsHeight, trailing.height) : itemsHeight
            var lineX: CGFloat = 0
            for index in line {
                let itemWidth: CGFloat = min(sizes[index].width, width)
                let itemHeight: CGFloat = sizes[index].height
                frames[index] = CGRect(x: lineX, y: y + (height - itemHeight) / 2, width: itemWidth, height: itemHeight)
                lineX += itemWidth + spacing
            }
            if number == 0 {
                trailingFrame = CGRect(
                    x: max(0, width - trailing.width), y: (height - trailing.height) / 2,
                    width: min(trailing.width, width), height: trailing.height)
            }
            y += height + (number == lines.count - 1 ? 0 : lineSpacing)
        }
        return Arrangement(frames: frames, trailing: trailingFrame, size: CGSize(width: width, height: y))
    }
}
